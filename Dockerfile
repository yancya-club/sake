# syntax=docker/dockerfile:1

FROM ruby:4.0-slim AS builder

RUN apt-get update -qq && \
    apt-get install -y --no-install-recommends \
      build-essential \
      git \
      libpq-dev \
      pkg-config && \
    rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY Gemfile Gemfile.lock* ./
RUN bundle config set --local without "development test" && \
    bundle install --jobs 4 --retry 3

FROM ruby:4.0-slim

RUN apt-get update -qq && \
    apt-get install -y --no-install-recommends \
      ca-certificates \
      libpq5 && \
    rm -rf /var/lib/apt/lists/* && \
    useradd -m -u 10001 sake

WORKDIR /app
COPY --from=builder /usr/local/bundle /usr/local/bundle
COPY --chown=sake:sake . .

ENV RACK_ENV=production \
    PORT=8080 \
    PUMA_THREADS=4

EXPOSE 8080
USER sake

CMD ["bundle", "exec", "puma", "-C", "config/puma.rb"]
