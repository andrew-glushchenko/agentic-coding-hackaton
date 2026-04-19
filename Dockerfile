# ================================
# Build stage
# ================================
FROM swift:6.1-noble AS build

RUN apt-get update && apt-get install -y libjemalloc-dev && rm -rf /var/lib/apt/lists/*

WORKDIR /build

# Resolve dependencies first (cache layer)
COPY Package.swift ./
COPY Package.resolved* ./
RUN swift package resolve

# Copy source and build
COPY . .
RUN swift build -c release --static-swift-stdlib \
    -Xlinker -ljemalloc

WORKDIR /staging
RUN cp "$(swift build --package-path /build -c release --show-bin-path)/App" ./ \
    && cp -r /build/Public ./Public 2>/dev/null || true

# ================================
# Run stage
# ================================
FROM ubuntu:noble

RUN apt-get update \
    && DEBIAN_FRONTEND=noninteractive apt-get install -y \
        libjemalloc2 ca-certificates tzdata curl \
    && rm -rf /var/lib/apt/lists/*

RUN useradd --user-group --create-home --system --skel /dev/null --home-dir /app vapor

WORKDIR /app
COPY --from=build --chown=vapor:vapor /staging /app
RUN mkdir -p /app/var/attachments /app/var/mail \
    && chown -R vapor:vapor /app/var

USER vapor:vapor
EXPOSE 8080

ENTRYPOINT ["./App"]
CMD ["serve", "--env", "production", "--hostname", "0.0.0.0", "--port", "8080"]
