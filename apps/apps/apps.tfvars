# Domain for all apps (each app gets <name>.${DOMAIN})
DOMAIN="example.com"

# Storage class for persistent volumes
STORAGE_CLASS="longhorn"

# Default admin credentials (change after first login)
ADMIN_USER="admin"
ADMIN_PASSWORD="CHANGE_ME"

# Enable/disable specific tools (true/false)
TOOLS_ENABLED=(
  grafana
  loki
  gitlab
  jenkins
  karma
  opensearch
  semaphore
  n8n
  keycloak
  vault
  sealed-secrets
  docker-registry
  nextcloud
  minio
  gitlab-runner
  nexus
  patroni
  kafka
  redpanda
  matrix
  element
  harbor
  wazuh
  openvas
)
