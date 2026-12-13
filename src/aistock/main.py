from enum import Enum

from fastapi import FastAPI
from pydantic import BaseModel

app =  FastAPI()


class HealthStatus(str, Enum):
    OK = "ok"


class HealthResponse(BaseModel):
    status: HealthStatus


@app.get("/health")
def health() -> HealthResponse:
    return HealthResponse(status=HealthStatus.OK)