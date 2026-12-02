[Unit]
Description=Multica API server
After=network-online.target multica-postgres.service
Wants=network-online.target
Requires=multica-postgres.service

[Service]
Type=simple
User=__USER__
Group=__GROUP__
WorkingDirectory=__ROOT__
EnvironmentFile=__ROOT__/conf/multica.env
ExecStartPre=__ROOT__/bin/migrate up
ExecStart=__ROOT__/bin/server
TimeoutStartSec=900
Restart=on-failure
RestartSec=5
LimitNOFILE=65535
StandardOutput=append:__ROOT__/logs/server.log
StandardError=append:__ROOT__/logs/server.log

[Install]
WantedBy=multi-user.target
