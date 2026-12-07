[Unit]
Description=Multica web (Next.js standalone)
After=network-online.target multica-server.service
Wants=network-online.target
Requires=multica-server.service

[Service]
Type=simple
User=__USER__
Group=__GROUP__
WorkingDirectory=__ROOT__/web
Environment=NODE_ENV=production
Environment=NEXT_TELEMETRY_DISABLED=1
Environment=PORT=__FRONTEND_PORT__
Environment=HOSTNAME=0.0.0.0
Environment=REMOTE_API_URL=__REMOTE_API_URL__
ExecStart=__NODE__ server.js
Restart=on-failure
RestartSec=5
StandardOutput=append:__ROOT__/logs/web.log
StandardError=append:__ROOT__/logs/web.log

[Install]
WantedBy=multi-user.target
