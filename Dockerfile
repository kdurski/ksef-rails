# syntax=docker/dockerfile:1
# check=error=true

ARG RUBY_VERSION=4.0.10
# Tailwind's standalone compiler cannot run under x86 emulation on Apple Silicon.
# Build CSS natively, using the same CLI release as the Rails development watcher.
FROM --platform=$BUILDPLATFORM docker.io/library/ruby:$RUBY_VERSION-slim-trixie AS css
WORKDIR /src
COPY Gemfile.lock ./
RUN gem install --no-document tailwindcss-ruby -v "$(awk -F '[()-]' '/^    tailwindcss-ruby / { print $3; exit }' Gemfile.lock)"
COPY app/ app/
RUN tailwindcss -i app/assets/tailwind/application.css -o /tailwind.css --minify

FROM docker.io/library/ruby:$RUBY_VERSION-slim-trixie AS base

WORKDIR /rails
ENV RAILS_ENV=production \
    BUNDLE_DEPLOYMENT=1 \
    BUNDLE_PATH=/usr/local/bundle \
    BUNDLE_WITHOUT=development:test:tui \
    HTTP_PORT=8080 \
    LOG_REQUESTS=false

RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y ca-certificates curl libjemalloc2 libvips42t64 libpq5 && \
    ln -s /usr/lib/$(uname -m)-linux-gnu/libjemalloc.so.2 /usr/local/lib/libjemalloc.so && \
    rm -rf /var/lib/apt/lists/*

ENV LD_PRELOAD=/usr/local/lib/libjemalloc.so

FROM base AS build
RUN apt-get update -qq && \
    apt-get install --no-install-recommends -y build-essential libpq-dev libssl-dev libyaml-dev pkg-config && \
    rm -rf /var/lib/apt/lists/*

COPY .tool-versions Gemfile Gemfile.lock ./
RUN test "$(ruby -e 'print RUBY_VERSION')" = "$(awk '$1 == "ruby" {print $2}' .tool-versions)" && \
    bundle install && \
    rm -rf ~/.bundle/ "${BUNDLE_PATH}"/ruby/*/cache && \
    bundle exec bootsnap precompile -j 1 --gemfile

COPY . .
COPY --from=css /tailwind.css app/assets/builds/tailwind.css
RUN rm app/assets/tailwind/application.css && \
    bundle exec bootsnap precompile -j 1 app/ lib/ && \
    SECRET_KEY_BASE_DUMMY=1 ./bin/rails assets:precompile && \
    rm -f tmp/local_secret.txt && \
    mkdir -p storage tmp/pids log && chmod 700 storage

FROM base
RUN groupadd --system --gid 1000 rails && \
    useradd --uid 1000 --gid 1000 --create-home rails
COPY --from=build /usr/local/bundle /usr/local/bundle
COPY --from=build --chown=rails:rails /rails /rails
USER 1000:1000

ENTRYPOINT ["/rails/bin/docker-entrypoint"]
EXPOSE 8080
CMD ["./bin/thrust", "./bin/rails", "server"]
