# Container image for emo-crond (system mode).
#
# Build from projects/emo-crond:
#   docker build -f packaging/Dockerfile -t emo-crond .
#
# The final image carries the compiled binary, the zoneinfo database the
# timezone layer reads, and /etc/emo-crond/jobs.emo. It runs as root so
# per-job `user` switching works; override the jobs file with a bind mount:
#   docker run --rm -v /path/jobs.emo:/etc/emo-crond/jobs.emo emo-crond

FROM debian:bookworm-slim AS build

RUN apt-get update \
  && apt-get install -y --no-install-recommends \
       ca-certificates curl gcc libc6-dev unzip \
  && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL https://www.emo-lang.cn/cdn/install.sh | sh
ENV PATH=/root/.emo/bin:$PATH

WORKDIR /src
COPY . .
RUN emo build -t c main.emo -o emo-crond

FROM debian:bookworm-slim

RUN apt-get update \
  && apt-get install -y --no-install-recommends tzdata \
  && rm -rf /var/lib/apt/lists/*

COPY --from=build /src/emo-crond /usr/local/bin/emo-crond
COPY examples/jobs.emo /etc/emo-crond/jobs.emo

ENTRYPOINT ["/usr/local/bin/emo-crond", "run", "--system"]
