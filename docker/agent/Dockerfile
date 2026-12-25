FROM python:3.11-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends curl git \
    && rm -rf /var/lib/apt/lists/*

ARG HERMES_AGENT_REF=v1.1.1

RUN git clone --branch "${HERMES_AGENT_REF}" --depth 1 https://github.com/outsourc-e/hermes-agent.git /app

WORKDIR /app

RUN pip install --no-cache-dir -e .

EXPOSE 8642

CMD ["hermes", "gateway", "run"]
