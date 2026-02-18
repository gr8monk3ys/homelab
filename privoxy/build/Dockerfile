FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y privoxy && rm -rf /var/lib/apt/lists/*
COPY privoxy.conf /etc/privoxy/config
EXPOSE 8118
CMD ["privoxy", "--no-daemon", "/etc/privoxy/config"]
