# 使用官方专门为非 root 优化的基础镜像
FROM nginxinc/nginx-unprivileged:alpine

# 复制自定义站点配置
COPY conf/nginx.conf /etc/nginx/conf.d/default.conf

# 镜像内部默认就已经是非 root 的 nginx 用户，无需手动 USER nginx

EXPOSE 8080

# 内置健康检查
HEALTHCHECK --interval=10s --timeout=3s --retries=3 \
    CMD wget -qO- http://127.0.0.1:8080/ || exit 1

