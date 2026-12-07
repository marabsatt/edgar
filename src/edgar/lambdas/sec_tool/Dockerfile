FROM public.ecr.aws/lambda/python:3.13 AS lambda-base
FROM python:3.13-slim-bookworm

WORKDIR /var/task
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/playwright \
    HOME=/tmp \
    XDG_CACHE_HOME=/tmp/.cache

COPY requirements.txt .
RUN python -m pip install --no-cache-dir -r requirements.txt \
    && python -m pip install --no-cache-dir awslambdaric

# Keep the browser executable read-only; Chromium writes its profile under /tmp.
RUN apt-get update \
    && apt-get install -y --no-install-recommends libatomic1 \
    && python -m playwright install --with-deps --only-shell chromium \
    && chmod -R a+rX /opt/playwright \
    && rm -rf /var/lib/apt/lists/*

COPY --from=lambda-base /usr/local/bin/aws-lambda-rie /usr/local/bin/aws-lambda-rie
COPY --chmod=755 entrypoint.sh /usr/local/bin/sec-tool-entrypoint
COPY lambda_function.py sec_tool.py ./

ENTRYPOINT ["/usr/local/bin/sec-tool-entrypoint"]
CMD ["lambda_function.lambda_handler"]
