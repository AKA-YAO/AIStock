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

CMD ["uvicorn", "aistock.main:app", "--host", "0.0.0.0", "--port", "8001"]
