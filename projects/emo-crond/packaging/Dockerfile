# Container image for emo-crond (system mode).
#
# Build from projects/emo-crond:
#   docker build -f packaging/Dockerfile -t emo-crond .
#
# The final image carries the compiled binary, the zoneinfo database the
# timezone layer reads, and /etc/emocrond/jobs.emo. It runs as root so
# per-job `user` switching works; override the jobs file with a bind mount:
#   docker run --rm -v /path/jobs.emo:/etc/emocrond/jobs.emo emo-crond

FROM debian:bookworm-slim AS build

RUN apt-get update \
  && apt-get install -y --no-install-recommends \
       ca-certificates curl gcc libc6-dev unzip \
  && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL https://www.emo-lang.cn/cdn/install.sh | sh
ENV PATH=/root/.emo/bin:$PATH

WORKDIR /src
COPY . .
RUN emo build -t c main.emo -o emocrond

FROM debian:bookworm-slim

RUN apt-get update \
  && apt-get install -y --no-install-recommends tzdata \
  && rm -rf /var/lib/apt/lists/*

COPY --from=build /src/emocrond /usr/local/bin/emocrond
COPY examples/jobs.conf /etc/emocrond/jobs.emo

ENTRYPOINT ["/usr/local/bin/emocrond", "run", "--system"]
