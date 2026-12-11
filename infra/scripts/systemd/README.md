# Systemd Timer — Kubernetes Backup

## Deploy on the control machine

```bash
# The service uses %h (home) as the base: %h/homelab-k8s/infra/scripts/...
# Adjust the path if the repo is not cloned at ~/homelab-k8s.
sed -i "s|%h/homelab-k8s|$HOME/homelab-k8s|g" kubernetes-backup.service

# Install for current user (no root needed)
mkdir -p ~/.config/systemd/user/
cp kubernetes-backup.service kubernetes-backup.timer ~/.config/systemd/user/

# Enable and start
systemctl --user daemon-reload
systemctl --user enable kubernetes-backup.timer
systemctl --user start kubernetes-backup.timer

# Verify
systemctl --user list-timers --all
```

## Manual trigger

```bash
systemctl --user start kubernetes-backup.service
journalctl --user -u kubernetes-backup.service -f
```

## Notes
- Backups are stored in `backups/kubernetes/YYYYMMDD_HHMMSS/`
- Retention: 30 days (auto-cleanup via ExecStartPost)
- To change retention, edit the `-mtime +30` value in the service file
- The backup pulls from all 3 masters — if one is down, others still succeed
