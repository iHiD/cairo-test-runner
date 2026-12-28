# target = alpine-latest
FROM alpine:3.24.4@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf AS builder

# set up Scarb
ARG VERSION=v2.14.0
ARG RELEASE=scarb-${VERSION}-x86_64-unknown-linux-musl

WORKDIR /opt/test-runner/bin/scarb
ADD https://github.com/software-mansion/scarb/releases/download/${VERSION}/${RELEASE}.tar.gz .
RUN tar -xf ${RELEASE}.tar.gz --strip-components=1 \
    && rm -rf ./doc \
    ./bin/scarb-cairo-language-server \
    ./bin/scarb-cairo-run \
    ./bin/scarb-snforge-test-collector

# build the tool that writes the traced copy of a program, with the Cairo compiler's own parser
FROM rust:1.100.0-alpine3.24@sha256:8d0e82abfdf9a38071e07cabc5afba4ddbe077631a80e4e742a760c38beadc33 AS line-trace

WORKDIR /line-trace
COPY line-trace/Cargo.toml line-trace/Cargo.lock ./
COPY line-trace/src src
RUN cargo build --release --locked

FROM alpine:3.24.4@sha256:f59abe656b692d901e184be3445e084786602108599d2a51d229c0f5a48c71bf AS runner

# install jq package to format test results
RUN apk add --no-cache jq

COPY --from=builder /opt/test-runner/bin/scarb /opt/test-runner/bin/scarb
ENV PATH=$PATH:/opt/test-runner/bin/scarb/bin

WORKDIR /opt/test-runner

COPY bin/run.sh bin/run.sh
COPY bin/build-program.sh bin/build-program.sh
COPY bin/run-program.sh bin/run-program.sh
COPY --from=line-trace /line-trace/target/release/worlds_lines bin/worlds_lines
COPY line-trace/worlds_trace.cairo line-trace/worlds_trace.cairo

ENTRYPOINT ["/opt/test-runner/bin/run.sh"]
