# syntax=docker/dockerfile:1
ARG RUBY_VERSION=3.4.10
FROM docker.io/library/ruby:${RUBY_VERSION}-slim-bookworm AS base

WORKDIR /app
ENV BUNDLE_PATH=/usr/local/bundle \
    BUNDLE_JOBS=4 \
    BUNDLE_RETRY=3 \
    RAILS_LOG_TO_STDOUT=1

# libpq5 for the pg gem at runtime; postgresql-client for pg_isready in the
# entrypoint; curl for the compose healthcheck; tini to forward SIGTERM to the
# Solid Queue supervisor so in-flight jobs shut down gracefully.
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y curl libpq5 postgresql-client tini && \
    rm -rf /var/lib/apt/lists/*

# ---------- build stage ----------
FROM base AS build
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y build-essential git libpq-dev pkg-config && \
    rm -rf /var/lib/apt/lists/*

# Gemfile layer first so gems only reinstall when the Gemfile changes.
COPY Gemfile Gemfile.lock ./
RUN bundle install && rm -rf "${BUNDLE_PATH}"/ruby/*/cache

COPY . .
RUN bundle exec bootsnap precompile --gemfile app/ lib/ || true

# ---------- runtime stage ----------
FROM base AS app
COPY --from=build ${BUNDLE_PATH} ${BUNDLE_PATH}
COPY --from=build /app /app

RUN groupadd --system --gid 1000 app && \
    useradd --system --uid 1000 --gid 1000 --create-home app && \
    mkdir -p log tmp/pids && \
    chown -R app:app /app
USER app:app

ENTRYPOINT ["/usr/bin/tini", "--", "/app/bin/docker-entrypoint"]
CMD ["bin/rails", "server", "-b", "0.0.0.0", "-p", "3000"]
