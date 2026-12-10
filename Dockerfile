FROM nginxinc/nginx-unprivileged:alpine

USER root
# 把日志输出重定向到控制台
RUN sed -i 's|/var/log/nginx/error.log|/dev/stderr|g; s|/var/log/nginx/access.log|/dev/stdout|g' /etc/nginx/nginx.conf
COPY conf/nginx.conf /etc/nginx/conf.d/default.conf
USER nginx

EXPOSE 8080

HEALTHCHECK --interval=10s --timeout=3s --retries=3 \
    CMD wget -qO- http://127.0.0.1:8080/ || exit 1

CMD ["nginx", "-e", "/dev/stderr", "-g", "daemon off;"]

