FROM public.ecr.aws/docker/library/python:3.13-slim

WORKDIR /app
RUN python -m pip install --no-cache-dir "boto3>=1.44.8" "fastapi>=0.122.0" "uvicorn>=0.38.0"
COPY research_agent.py .
EXPOSE 8080
CMD ["uvicorn", "research_agent:app", "--host", "0.0.0.0", "--port", "8080"]
