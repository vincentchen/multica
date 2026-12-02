[Unit]
Description=Multica portable PostgreSQL
After=network.target

[Service]
Type=forking
User=__USER__
Group=__GROUP__
Environment=LD_LIBRARY_PATH=__ROOT__/pg/lib
ExecStart=__ROOT__/pg/bin/pg_ctl -D __ROOT__/data/pgdata -l __ROOT__/logs/postgres.log -w -t 120 start
ExecStop=__ROOT__/pg/bin/pg_ctl -D __ROOT__/data/pgdata -m fast -w -t 120 stop
PIDFile=__ROOT__/data/pgdata/postmaster.pid
TimeoutStartSec=180
TimeoutStopSec=180
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
