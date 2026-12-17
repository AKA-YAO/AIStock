# AIStock 部署手册

> 适用环境：阿里云 ECS（Alibaba Cloud Linux / CentOS / Rocky），单机部署，暂时没有域名（先用公网 IP 访问），代码在公开的 GitHub 仓库。
>
> 预计耗时：30–60 分钟。
>
> 命令里出现 `<公网IP>` 的地方，换成你服务器的公网 IP。**本机**指你自己的 Windows 电脑（用 Git Bash 执行），**服务器**指阿里云 ECS。

## 目录

- 0. 方案说明
- 1. 准备清单
- 2. 服务器初始化
- 3. 仓库里的部署文件
- 4. 首次手动部署
- 5. 接入自动部署
- 6. 监控与兜底
- 7. 日常运维
- 8. 排障
- 9. 验证清单

---

## 0. 方案说明

### 0.1 整体架构

```
你的电脑                         GitHub
   │  git push main               │
   └─────────────────────────────►│ Actions：跑测试 → SSH 登录服务器
                                  │
                                  ▼
                        阿里云 ECS（单机）
                        ┌──────────────────────────────┐
   公网 :80 ───────────►│ caddy 容器（反向代理）         │
                        │      │                       │
                        │      ▼                       │
                        │ app 容器（FastAPI，端口 8000） │
                        │ 只在容器网络内可见             │
                        └──────────────────────────────┘
```

一次自动部署的过程：

1. 你 push 到 `main`。
2. GitHub Actions 跑测试，测试不过就停下，不部署。
3. 测试通过后，Actions 通过 SSH 登录服务器，把服务器上的代码重置到这次 push 的 commit，重新构建并启动容器。
4. 健康检查通过才算成功；如果失败，自动回滚到上一个 commit 并重新启动。

### 0.2 为什么这么选

| 决定 | 理由 |
|---|---|
| 用 Docker Compose，而不是在服务器上直接装 Python 跑 | 服务器上跑的就是仓库里的版本，不会出现"我本地是好的"；以后加数据库、Redis、定时任务，只是 compose 文件里多一个服务，不用在服务器上手工装东西。代价是多一层 Docker，以及构建要花几分钟。 |
| 在服务器上构建镜像，不走"GitHub 构建镜像 → 推到镜像仓库 → 服务器拉取" | 省掉镜像仓库、凭据和跨境拉取。当前只有一个服务，够用。以后构建太慢再换，compose 文件不用改。 |
| 用 Caddy 做入口，不用 Nginx + certbot | 证书自动申请、自动续期。现在没有域名，就让它监听 80 端口；以后有域名了只改一个配置项，自动切到 HTTPS。 |
| 用 GitHub Actions 部署，不自己搭 runner | 不用在服务器上常驻额外程序；push 即上线，测试不过不部署。 |
| 不选 K8s / SAE / 函数计算 | 单机单服务用这些，成本和复杂度都更高；函数计算有冷启动，也不适合股票数据这类长时间、有状态的任务。 |

### 0.3 执行顺序

1. 第 2 章：服务器初始化（一次性）
2. 第 4 章：首次手动部署
3. 第 5 章：接入自动部署
4. 第 6 章：监控与兜底

第 3 章的文件已经在仓库里，不需要你创建。

关于提交顺序：第 4 章需要服务器从 GitHub 拉代码，所以第 3 章的文件要先 push 到 `main`。建议分两次提交：

- 第一次：提交除 `.github/workflows/deploy.yml` 以外的文件。
- 第二次：等第 5 章配好 Secrets 之后，再提交 `deploy.yml`。

如果一次性全提交了，Actions 会因为 Secrets 还没配而失败一次（红色）。这不影响线上，配好 Secrets 后在 Actions 页面手动触发一次即可。

---

## 1. 准备清单

| 需要的东西 | 说明 |
|---|---|
| 服务器公网 IP | 阿里云控制台 → 云服务器 ECS → 实例列表 → 「公网 IP」列 |
| root 登录方式 | 密码或密钥对。Alibaba Cloud Linux 默认用户是 root |
| GitHub 账号 | 对 AIStock 仓库有推送权限 |
| Git Bash | Windows 上用来执行 `ssh`、`ssh-keygen`。装了 Git for Windows 就有 |

---

## 2. 服务器初始化

### 2.1 登录服务器

**执行**（本机）：

```bash
ssh root@<公网IP>
```

如果用的是密钥对：

```bash
ssh -i <私钥文件路径> root@<公网IP>
```

**预期结果**：提示符变成 `root@...#`。第一次连接会问 `Are you sure you want to continue connecting (yes/no)?`，输入 `yes`。

### 2.2 确认系统版本和资源

**执行**（服务器）：

```bash
cat /etc/os-release
free -m
df -h /
nproc
```

**预期结果**：

- `PRETTY_NAME` 是 `Alibaba Cloud Linux 3...`、`Rocky Linux 9...` 或 `CentOS Linux 8...`
- `free -m` 里 `Mem:` 的总计 ≥ 2000
- `df -h /` 里 `Avail` ≥ 10G

**如果出错**：

- 如果是 `CentOS Linux 7`：CentOS 7 已停止维护，软件源里没有 Docker Compose 插件。在控制台「实例 → 更多 → 磁盘和镜像 → 更换操作系统」换成 Alibaba Cloud Linux 3。**注意：更换操作系统会清空系统盘**，有数据先备份。

### 2.3 检查安全组

**执行**（阿里云控制台）：

1. 云服务器 ECS → 实例 → 点击实例 ID → 「安全组」页签 → 点击安全组 ID → 「配置规则」→「入方向」。
2. 确认有下面三条规则，没有就点「手动添加」：

| 端口范围 | 协议 | 授权对象 | 用途 |
|---|---|---|---|
| 22 | TCP | 0.0.0.0/0 | SSH |
| 80 | TCP | 0.0.0.0/0 | HTTP |
| 443 | TCP | 0.0.0.0/0 | HTTPS（现在用不到，先开好） |

**预期结果**：三条规则都在，状态为「允许」。

说明：22 端口对公网开放，是因为 GitHub Actions 需要 SSH 登录服务器，而 GitHub 的出口 IP 会变，没法写死白名单。安全靠 2.7 的"只允许密钥登录"来保证。

### 2.4 安装 Docker

**执行**（服务器，整段复制）：

```bash
sudo dnf install -y dnf-plugins-core git
sudo dnf install -y docker-ce docker-compose-plugin
sudo systemctl enable --now docker
docker --version
docker compose version
```

**预期结果**：

- 最后两行分别输出 `Docker version 2x.x.x` 和 `Docker Compose version v2.2x.x`。Compose 版本必须 ≥ 2.20。
- `systemctl enable --now docker` 让 Docker 开机自启并立即启动。

**如果出错**：

- `No match for argument: docker-ce`：系统自带源里没有。改用阿里云的 Docker 源：

  ```bash
  sudo dnf config-manager --add-repo https://mirrors.aliyun.com/docker-ce/linux/centos/docker-ce.repo
  # Alibaba Cloud Linux 的版本号是 3，源里没有这个目录，需要改成 8
  sudo sed -i 's/\$releasever/8/g' /etc/yum.repos.d/docker-ce.repo
  sudo dnf install -y docker-ce docker-compose-plugin
  sudo systemctl enable --now docker
  ```

- `docker compose version` 报 `unknown command: docker compose`：Compose 插件没装上，执行 `sudo dnf install -y docker-compose-plugin`。
- `Cannot connect to the Docker daemon`：Docker 服务没起来。`sudo systemctl status docker` 看报错，再 `sudo systemctl restart docker`。

### 2.5 配置镜像加速

Docker 官方镜像仓库在国内访问很慢，改用阿里云的加速地址。

**执行**：

1. 阿里云控制台 → 容器镜像服务 ACR → 左侧「镜像工具」→「镜像加速器」→ 复制「我的镜像加速器地址」，形如 `https://abc123.mirror.aliyuncs.com`。
2. 在服务器上先看有没有已有配置：

   ```bash
   cat /etc/docker/daemon.json 2>/dev/null
   ```

3. 如果没有输出，执行（把 `<你的加速器地址>` 换成第 1 步复制的地址）：

   ```bash
   sudo mkdir -p /etc/docker
   sudo tee /etc/docker/daemon.json > /dev/null <<'EOF'
   {
     "registry-mirrors": ["<你的加速器地址>"]
   }
   EOF
   sudo systemctl restart docker
   docker info | grep -A 2 "Registry Mirrors"
   ```

   如果第 2 步有输出，说明已有配置，把 `registry-mirrors` 这一项加进去，不要直接覆盖整个文件。

**预期结果**：`docker info` 的输出里有 `Registry Mirrors:`，下面是刚填的地址。

**如果出错**：地址要带 `https://`。重启 Docker 失败时，`sudo journalctl -u docker -n 50` 看日志。

### 2.6 创建部署用户

日常部署不用 root。创建 `deploy` 用户，并生成一把专供部署用的 SSH 密钥。

**执行**（本机，生成密钥）：

```bash
ssh-keygen -t ed25519 -f ~/.ssh/aistock-deploy -C "github-actions" -N ""
cat ~/.ssh/aistock-deploy.pub
```

- `-N ""` 表示不设密码，因为自动化登录没法输入密码。
- 私钥文件 `~/.ssh/aistock-deploy` 相当于密码，**不要发给任何人，不要提交到 Git**。第 5 章会把它填进 GitHub Secrets。

**执行**（服务器，把 `<刚才输出的公钥内容>` 换成上一步 `cat` 出来的整行，以 `ssh-ed25519` 开头、`github-actions` 结尾）：

```bash
sudo useradd -m -s /bin/bash deploy
sudo usermod -aG docker deploy
sudo mkdir -p /home/deploy/.ssh
sudo chmod 700 /home/deploy/.ssh
echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILJJf9Vbn/baf1gmtUhHqTnow3I9DjhPh2RiNmeYP7Cb github-actions" | sudo tee /home/deploy/.ssh/authorized_keys
sudo chmod 600 /home/deploy/.ssh/authorized_keys
sudo chown -R deploy:deploy /home/deploy/.ssh
```

**预期结果**：命令没有报错。`deploy` 用户加入 `docker` 组后，可以不用 sudo 直接执行 docker 命令。

**如果出错**：`useradd: user 'deploy' already exists` 说明用户已存在，后面的命令照常执行即可。

### 2.7 验证密钥登录，然后关闭密码登录

**执行**（本机，**新开一个窗口**，不要关掉原来的 root 窗口）：

```bash
ssh -i ~/.ssh/aistock-deploy deploy@<公网IP>
```

**预期结果**：登录成功，提示符是 `deploy@...$`。登录后执行 `docker ps`，能正常输出，没有权限报错。

确认没问题后，回到 **root 窗口**（服务器）执行：

```bash
sudo cp /etc/ssh/sshd_config /etc/ssh/sshd_config.bak
sudo sed -i 's/^#\?PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config
sudo grep -n "^PasswordAuthentication" /etc/ssh/sshd_config
sudo systemctl reload sshd
```

**预期结果**：最后输出 `PasswordAuthentication no`。

**如果出错**：

- 密钥登录失败：检查公钥是否完整粘贴进了 `authorized_keys`，以及 2.6 里的权限命令是否都执行了。
- **不要在密钥登录确认成功之前关闭密码登录**，否则可能把自己锁在门外。万一锁死了，用阿里云控制台的「远程连接（VNC）」登录修复。

说明：关闭密码登录后，服务器只接受密钥登录，靠猜密码的爆破就无效了。

---

## 3. 仓库里的部署文件

这些文件已经在仓库里，不用你创建。本章解释每个文件的作用，并附上完整内容，方便你对照。

### 3.1 `Dockerfile`

作用：把应用打包成一个镜像。

- 基础镜像 `python:3.12-slim-bookworm`
- 用 `uv` 按 `uv.lock` 安装依赖，保证和本机开发时装的版本完全一致
- `--no-dev`：测试用的 pytest 不进生产镜像
- 先装依赖、再拷代码：只要依赖没变，重新构建时就不用再装一遍
- 用非 root 用户运行

```dockerfile
# 基础镜像：Python 3.12，与 .python-version 保持一致
FROM python:3.12-slim-bookworm

# PyPI 镜像源：默认用阿里云，国内服务器拉取更稳定
# 需要换源时：docker compose build --build-arg PYPI_INDEX=https://pypi.org/simple
ARG PYPI_INDEX=https://mirrors.aliyun.com/pypi/simple/

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    UV_INDEX_URL=${PYPI_INDEX} \
    UV_PROJECT_ENVIRONMENT=/opt/venv \
    UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    PATH="/opt/venv/bin:${PATH}"

# uv 版本与 uv.lock 里 uv_build 的版本约束保持一致
RUN pip install --no-cache-dir --index-url "${PYPI_INDEX}" uv==0.13.15

WORKDIR /app

# 第一步只拷贝依赖声明，利用 Docker 层缓存：只要依赖没变，就不用重新安装
COPY pyproject.toml uv.lock ./
RUN uv sync --frozen --no-dev --no-install-project

# 第二步拷贝业务代码，并安装项目本身
COPY src/ ./src/
RUN uv sync --frozen --no-dev

# 用非 root 用户运行
USER 1000:1000

EXPOSE 8000

CMD ["uvicorn", "aistock.main:app", "--host", "0.0.0.0", "--port", "8000"]
```

### 3.2 `docker-compose.yml`

作用：定义 app 和 caddy 两个容器怎么跑。

- `app` 不把端口映射到宿主机，公网访问不到它，只能通过 caddy
- `healthcheck`：每 30 秒访问一次 `/health`，不通就标记为不健康
- `restart: unless-stopped`：容器挂了自动重启，服务器重启后也会自动启动
- 日志限制大小：单个文件 10MB，最多 3 个，避免日志把磁盘撑满
- `caddy` 等 `app` 健康后才启动

```yaml
services:
  app:
    build:
      context: .
    image: aistock:local
    restart: unless-stopped
    env_file:
      - .env
    # 只在容器网络内暴露 8000，不映射到宿主机；公网流量统一走 caddy
    expose:
      - "8000"
    healthcheck:
      test: ["CMD", "python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=3)"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 10s
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"

  caddy:
    image: caddy:2-alpine
    restart: unless-stopped
    ports:
      - "80:80"
      - "443:443"
    environment:
      # 无域名时为 :80（纯 HTTP）；有域名后改成域名，Caddy 会自动启用 HTTPS
      SITE_ADDRESS: ${SITE_ADDRESS:-:80}
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - caddy_data:/data
      - caddy_config:/config
    depends_on:
      app:
        condition: service_healthy
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"

volumes:
  caddy_data:
  caddy_config:
```

### 3.3 `Caddyfile`

作用：Caddy 的配置。把收到的请求转发给 app 容器，并开启压缩。

```caddyfile
# SITE_ADDRESS 由 docker-compose.yml 传入
# 无域名时为 :80（纯 HTTP）；有域名后改成域名，例如 aistock.example.com，Caddy 会自动申请并续期 HTTPS 证书
{$SITE_ADDRESS::80} {
    encode zstd gzip
    reverse_proxy app:8000
}
```

### 3.4 `.env.example`

作用：配置模板。服务器上会复制成 `.env` 后使用；`.env` 不进 Git。

```dotenv
# 站点地址
# 无域名时：:80（纯 HTTP）
# 有域名并备案后：改成域名，例如 aistock.example.com，Caddy 会自动启用 HTTPS
SITE_ADDRESS=:80

# 以下预留给应用读取，目前不影响行为
APP_ENV=prod
LOG_LEVEL=info
```

### 3.5 `.dockerignore`

作用：构建镜像时忽略这些文件，减小上传体积，避免把 `.env` 打进镜像。

```text
.git
.github
.idea
.venv
__pycache__
*.pyc
.pytest_cache
.env
tests
*.md
```

### 3.6 `tests/test_health.py`

作用：一个最小测试，检查 `/health` 返回 200 和 `{"status":"ok"}`。自动部署前会跑它，测试不过就不部署。

```python
from fastapi.testclient import TestClient

from aistock.main import app

client = TestClient(app)


def test_health() -> None:
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}
```

它依赖 pytest 开发依赖，添加命令是 `uv add --dev pytest`（会更新 `pyproject.toml` 和 `uv.lock`）。

### 3.7 `.github/workflows/deploy.yml`

作用：自动部署流程。push 到 `main` → 跑测试 → SSH 登录服务器部署，失败自动回滚。需要 4 个 GitHub Secrets，见第 5 章。

```yaml
name: Deploy

on:
  push:
    branches: [main]
  workflow_dispatch:

# 同一时间只允许一个部署；新的部署排队等待，不中断进行中的部署
concurrency:
  group: deploy-prod
  cancel-in-progress: false

jobs:
  test:
    name: Test
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: astral-sh/setup-uv@v6
        with:
          version: "0.13.15"
          python-version: "3.12"
      - run: uv sync --frozen --dev
      - run: uv run pytest

  deploy:
    name: Deploy to Aliyun ECS
    needs: test
    if: github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    steps:
      - name: 通过 SSH 部署
        env:
          SSH_HOST: ${{ secrets.SSH_HOST }}
          SSH_USER: ${{ secrets.SSH_USER }}
          SSH_KEY: ${{ secrets.SSH_KEY }}
          SSH_KNOWN_HOSTS: ${{ secrets.SSH_KNOWN_HOSTS }}
          DEPLOY_SHA: ${{ github.sha }}
        run: |
          set -euo pipefail
          mkdir -p ~/.ssh
          install -m 600 /dev/null ~/.ssh/id_deploy
          printf '%s\n' "$SSH_KEY" > ~/.ssh/id_deploy
          printf '%s\n' "$SSH_KNOWN_HOSTS" > ~/.ssh/known_hosts
          ssh -i ~/.ssh/id_deploy -o BatchMode=yes "$SSH_USER@$SSH_HOST" "DEPLOY_SHA=$DEPLOY_SHA bash -s" <<'REMOTE'
          set -euo pipefail
          cd "$HOME/aistock"
          PREV=$(git rev-parse HEAD)
          git fetch origin main
          git reset --hard "$DEPLOY_SHA"
          if ! docker compose up -d --build --wait --wait-timeout 180; then
            echo "部署失败，回滚到 $PREV"
            git reset --hard "$PREV"
            docker compose up -d --build --wait --wait-timeout 180
            exit 1
          fi
          docker image prune -f
          REMOTE
```

---

## 4. 首次手动部署

前提：第 3 章的文件已经 push 到 GitHub 的 `main` 分支。

### 4.1 拉代码并启动

**执行**（本机）：

```bash
ssh -i ~/.ssh/aistock-deploy deploy@<公网IP>
```

**执行**（服务器）：

```bash
git clone https://github.com/AKA-YAO/AIStock.git ~/aistock
cd ~/aistock
cp .env.example .env
docker compose up -d --build --wait --wait-timeout 180
```

**预期结果**：

- 第一次构建要拉基础镜像、装依赖，需要几分钟。
- 最后没有报错，输出里能看到 `Healthy`。

**如果出错**：对照第 8 章。

### 4.2 在服务器上验证

**执行**（服务器）：

```bash
docker compose ps
curl -i http://127.0.0.1/health
```

**预期结果**：

- `docker compose ps` 显示两行：`aistock-app-1` 状态是 `Up (healthy)`，`aistock-caddy-1` 状态是 `Up`。
- `curl` 输出里有 `HTTP/1.1 200 OK` 和 `{"status":"ok"}`。

### 4.3 从公网验证

**执行**（本机）：

```bash
curl -i http://<公网IP>/health
```

**预期结果**：`HTTP/1.1 200 OK` 和 `{"status":"ok"}`。用浏览器打开 `http://<公网IP>/health` 也一样。

**如果出错**：服务器上正常、公网访问不了，多半是安全组或防火墙，见 8.4。

---

## 5. 接入自动部署

### 5.1 准备 4 个值

**执行**（本机）：

```bash
echo "SSH_HOST=<公网IP>"
echo "SSH_USER=deploy"
echo "--- SSH_KEY ---"
cat ~/.ssh/aistock-deploy
echo "--- SSH_KNOWN_HOSTS ---"
ssh-keyscan -H <公网IP> 2>/dev/null
```

| Secret 名称 | 值 |
|---|---|
| `SSH_HOST` | 服务器公网 IP |
| `SSH_USER` | `deploy` |
| `SSH_KEY` | `cat ~/.ssh/aistock-deploy` 的全部内容，从 `-----BEGIN OPENSSH PRIVATE KEY-----` 到 `-----END OPENSSH PRIVATE KEY-----`，这两行也要包括 |
| `SSH_KNOWN_HOSTS` | `ssh-keyscan -H` 的输出，一行或多行 `\|<一串字符>\| ssh-ed25519 AAAA...` |

`SSH_KNOWN_HOSTS` 是服务器的身份指纹，用来防止有人冒充你的服务器。不填的话，GitHub 的 runner 不认识这台服务器，会拒绝连接。

### 5.2 填进 GitHub

1. 打开 `https://github.com/AKA-YAO/AIStock` → Settings → Secrets and variables → Actions。
2. 点「New repository secret」，依次添加上面 4 个。名字必须完全一致，区分大小写。

### 5.3 触发第一次自动部署

前提：`deploy.yml` 已经 push 到 `main`。

**执行**：GitHub 仓库页面 → Actions → 左侧「Deploy」→ 右侧「Run workflow」→ 分支选 `main` → 点绿色按钮。

**预期结果**：

- 出现两个任务：`Test` 和 `Deploy to Aliyun ECS`，依次变成绿色对勾。全程 1–3 分钟。
- 部署过程中访问 `http://<公网IP>/health` 仍然正常。

**如果出错**：点进红色的任务，看最后几行日志，对照第 8 章。

### 5.4 确认部署的是最新代码

**执行**（服务器）：

```bash
cd ~/aistock && git log -1 --oneline
```

**预期结果**：commit 号和 GitHub 上 `main` 分支最新的一致。

以后每次 push 到 `main` 都会自动跑"测试 → 部署"，不需要再手动触发。

### 5.5 回滚演练（建议做一次）

目的：确认部署失败时能自动恢复。做法：故意把 Dockerfile 里的端口改成错的，让容器启动后健康检查不通过。

1. 本机修改 `Dockerfile` 最后一行，把 `--port", "8000"` 改成 `--port", "8001"`，commit 并 push 到 `main`。
2. 打开 Actions：这次 `Test` 是绿的，`Deploy to Aliyun ECS` 变红，日志最后有「部署失败，回滚到 ...」。
3. 访问 `http://<公网IP>/health`，已经恢复正常（中间可能有几秒 502）。
4. 把 `Dockerfile` 改回 `8000`，commit 并 push，部署重新变绿。

演练完记得把端口改回来。

---

## 6. 监控与兜底

没有运维盯着，靠告警和自动恢复。

### 6.1 资源报警

**执行**（阿里云控制台）：

1. 云监控 → 报警服务 → 联系人 → 创建联系人（填手机号或邮箱），再创建一个联系人组，把自己加进去。
2. 报警服务 → 报警规则 → 创建报警规则：
   - 产品：云服务器 ECS；实例：你的服务器
   - 规则 1：磁盘使用率 > 80%
   - 规则 2：CPU 使用率 > 80%，连续 5 分钟
   - 规则 3：内存使用率 > 85%
   - 通知对象：刚才的联系人组

**预期结果**：规则列表里出现三条，状态「正常」。

### 6.2 站点监控

监控网站能不能从外面访问。

**执行**：云监控 → 网络分析与监控 → 站点监控 → 创建任务：

- 任务类型：HTTP
- 地址：`http://<公网IP>/health`
- 探测频率：5 分钟
- 报警规则：不可用或响应时间过长时通知

**预期结果**：任务状态「正常」，几分钟后有探测数据。

### 6.3 自动快照

服务器被误删文件或系统损坏时，可以从快照恢复。

**执行**：ECS → 云盘 → 找到这台服务器的系统盘 → 快照 → 自动快照策略 → 创建策略（每天一次，保留 7 天）→ 把系统盘关联上。

**预期结果**：策略列表里能看到，关联磁盘数为 1。快照按占用空间计费，系统盘内容不多，费用很低。

### 6.4 自动恢复（已配置，无需操作）

- 容器异常退出 → `restart: unless-stopped` 自动重启
- 服务器重启 → Docker 开机自启，容器自动启动
- 部署失败 → 自动回滚到上一个 commit
- 日志过大 → 自动轮转

---

## 7. 日常运维

以下命令都在服务器上用 `deploy` 用户执行，先 `cd ~/aistock`。

### 7.1 看状态和日志

```bash
docker compose ps                 # 容器状态
docker compose logs -f app        # 实时看应用日志，Ctrl+C 退出
docker compose logs --tail 100 caddy
```

### 7.2 重启

```bash
docker compose restart app
```

### 7.3 更新代码

正常情况：push 到 `main` 后自动完成。

手动更新：

```bash
git fetch origin main && git reset --hard origin/main
docker compose up -d --build --wait --wait-timeout 180
```

### 7.4 回滚到某个历史版本

```bash
git log --oneline -10             # 找到要回到的 commit
git reset --hard <commit号>
docker compose up -d --build --wait --wait-timeout 180
```

回滚之后，如果想让自动部署继续正常工作，记得把 GitHub 上的 `main` 分支也改回对应代码（或 revert 掉出问题的提交）。

### 7.5 改配置

```bash
vim .env                          # 或 nano .env
docker compose up -d              # 重新读取 .env
```

### 7.6 清理磁盘

```bash
df -h /                           # 看磁盘使用
docker system df                  # 看 Docker 占了多少
docker image prune -f             # 删掉不用的镜像
docker builder prune -f           # 删掉构建缓存
```

不要执行 `docker system prune --volumes`：`--volumes` 会删掉数据卷。

### 7.7 以后有域名了：切换到 HTTPS

现在用 IP 走 HTTP，数据是明文传输的。接口涉及登录或敏感数据时，建议尽快上 HTTPS。

1. **备案**：大陆服务器必须完成 ICP 备案，域名才能通过 80/443 访问。阿里云控制台 → 备案 → 按流程提交，一般需要 1–3 周。
2. **解析**：云解析 DNS → 添加 A 记录，主机记录填 `@`，记录值填服务器公网 IP。
3. **改配置**（服务器）：

   ```bash
   cd ~/aistock
   sed -i 's/^SITE_ADDRESS=.*/SITE_ADDRESS=你的域名/' .env
   docker compose up -d
   ```

4. **验证**：`curl -i https://你的域名/health` 返回 200。

Caddy 会自动申请和续期证书，不用手动操作。80 端口要保持对公网开放，证书申请时的验证需要它。

### 7.8 以后要加数据库

在 `docker-compose.yml` 里加一个 `db` 服务和对应的数据卷，`app` 用 `depends_on` 连上。几点注意：

- 数据库端口不要映射到宿主机公网
- 定期备份，例如 `docker compose exec -T db pg_dump -U <用户> <库名> > backup.sql`，并把备份文件传到阿里云 OSS。只放在服务器上的话，服务器坏了备份也没了
- 加了数据库后，自动快照只能恢复整盘，不能代替数据库备份

---

## 8. 排障

### 8.1 装 Docker

| 现象 | 原因 | 处理 |
|---|---|---|
| `No match for argument: docker-ce` | 系统源里没有 | 用 2.4 里的阿里云源命令 |
| `docker compose version` 报 `unknown command` | Compose 插件没装 | `sudo dnf install -y docker-compose-plugin` |
| `Cannot connect to the Docker daemon` | Docker 没启动，或当前用户不在 docker 组 | `sudo systemctl restart docker`；`deploy` 用户退出后重新登录一次 |

### 8.2 构建镜像

| 现象 | 原因 | 处理 |
|---|---|---|
| 拉 `python:3.12-slim-bookworm` 超时或失败 | 镜像加速没配好 | `docker info \| grep -A 2 "Registry Mirrors"` 确认；没配好回 2.5 |
| `uv sync` 下载依赖超时 | PyPI 镜像访问不了 | 换官方源：`docker compose build --build-arg PYPI_INDEX=https://pypi.org/simple` |
| `env file .../.env not found` | 忘了复制 `.env` | `cp .env.example .env` |

### 8.3 启动

| 现象 | 原因 | 处理 |
|---|---|---|
| `--wait` 超时，或 app 显示 `unhealthy` | 应用启动失败 | `docker compose logs app` 看最后的报错 |
| Actions 里报 `cd: /home/deploy/aistock: No such file or directory` | 仓库没 clone 到这个目录 | 回 4.1 重新 clone |
| `git reset --hard` 报权限错误 | 仓库目录不属于 deploy | `sudo chown -R deploy:deploy /home/deploy/aistock` |

### 8.4 公网访问不了

服务器上 `curl http://127.0.0.1/health` 正常，但外面访问不了。按顺序排查：

1. 安全组：80 端口是否放行（2.3）。
2. 防火墙：

   ```bash
   sudo systemctl is-active firewalld
   ```

   输出 `active` 时放行 80 和 443：

   ```bash
   sudo firewall-cmd --add-service=http --permanent
   sudo firewall-cmd --add-service=https --permanent
   sudo firewall-cmd --reload
   ```

3. Caddy：`docker compose ps` 看 caddy 是否 `Up`；`docker compose logs caddy` 看报错。

### 8.5 GitHub Actions

| 现象 | 原因 | 处理 |
|---|---|---|
| `Permission denied (publickey)` | 公钥没配好，或 `SSH_USER` 写错 | 检查 `/home/deploy/.ssh/authorized_keys` 里有没有以 `github-actions` 结尾的那一行；检查目录权限 700、文件权限 600；检查 Secret 名字 |
| `Host key verification failed` | `SSH_KNOWN_HOSTS` 不对 | 本机重新 `ssh-keyscan -H <公网IP>`，更新 Secret |
| `ssh: Could not resolve hostname` | `SSH_HOST` 填错 | 改成公网 IP |
| 部署任务一直排队 | 上一次部署还没结束 | 等它结束，或在 Actions 页面取消 |

### 8.6 磁盘满了

```bash
df -h /
docker system df
```

然后按 7.6 清理。

---

## 9. 验证清单

- [ ] `docker --version`、`docker compose version` 都有输出
- [ ] `docker info` 里有 `Registry Mirrors`
- [ ] `docker compose ps`：app 为 `Up (healthy)`，caddy 为 `Up`
- [ ] 服务器上 `curl http://127.0.0.1/health` 返回 200
- [ ] 本机 `curl http://<公网IP>/health` 返回 200
- [ ] push 后 Actions 的 Test 和 Deploy 都变绿
- [ ] 服务器上 `git log -1 --oneline` 等于 GitHub 上 `main` 的最新 commit
- [ ] 回滚演练通过：改坏后部署变红，网站自动恢复
- [ ] 服务器 `sudo reboot` 后，等 1–2 分钟，公网 `/health` 自动恢复
- [ ] 云监控报警、站点监控、自动快照都已配置
