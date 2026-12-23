// PM2 进程定义：在服务器上 `pm2 start ecosystem.config.js --env production`
module.exports = {
  apps: [
    {
      name: 'hdmp-rustdesk-api',
      script: './server.js',
      cwd: __dirname,
      instances: 1,
      exec_mode: 'fork',
      autorestart: true,
      max_memory_restart: '120M',
      env: {
        NODE_ENV: 'production',
        PORT: '21114',
        HOST: '127.0.0.1',
        DATA_DIR: __dirname + '/data',
        RELEASE_URL: 'https://api.hdmp.cn/releases/latest',
        SITE_URL: 'https://hdmp.cn',
        // ADMIN_TOKEN 由部署时用 `ADMIN_TOKEN=xxx pm2 restart hdmp-rustdesk-api --update-env` 注入，
        // 不要写进这个文件。
        ADMIN_TOKEN: '',
      },
    },
  ],
};
