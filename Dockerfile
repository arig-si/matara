ARG ELIXIR_VERSION=1.20.5
ARG OTP_VERSION=29.1.2
ARG DEBIAN_VERSION=trixie-20261123-slim

FROM scratch AS design-system
ADD https://github.com/arig-si/ducktory-design-system.git#main /

# Build on the target platform so ERTS, native dependencies, and asset tools match.
FROM hexpm/elixir:${ELIXIR_VERSION}-erlang-${OTP_VERSION}-debian-${DEBIAN_VERSION} AS builder

RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential ca-certificates git \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
ENV MIX_ENV=prod

RUN mix local.hex --force && mix local.rebar --force

COPY mix.exs mix.lock ./
RUN mix deps.get --only prod --check-locked

COPY config/config.exs config/prod.exs config/
RUN mix deps.compile

COPY priv priv
COPY lib lib
COPY assets assets
COPY --from=design-system /src /ducktory-design-system/src
RUN mix compile && mix assets.deploy

COPY config/runtime.exs config/
COPY rel rel
RUN mix release

FROM debian:${DEBIAN_VERSION} AS final

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates curl git libncurses6 libsctp1 libstdc++6 openssl \
    && rm -rf /var/lib/apt/lists/* \
    && install -d -m 0750 -o nobody -g nogroup /data/matara /app/tmp

ENV LANG=C.UTF-8
ENV MATARA_FILES_DIR=/data/matara

WORKDIR /app
COPY --from=builder /app/_build/prod/rel/matara ./

USER nobody:nogroup
EXPOSE 4000
# Pass a release command such as bin/first-owner to replace the default server.
CMD ["/app/bin/server"]
