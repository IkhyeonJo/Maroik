#!/bin/bash

# =============================================================================
# Maroik Backup Script
# =============================================================================
# Purpose: Collect the server-only data — the three things the Maroik repository does not carry — and
#          archive them as Maroik-Backup-YYYY-MM-DD-HH-MM-SS.tar.xz next to the clone (in its parent folder)
#
#          Maroik-Backup-YYYY-MM-DD-HH-MM-SS/
#            ├─ .env.prod
#            ├─ Maroik.DB/PostgreSQL/SQL_Init_Script/Production/Init.sql   (pg_dump of Maroik.PostgreSQL)
#            └─ Maroik.FileStorage/upload/                          (Maroik.FileStorage:/app/upload)
#
#          Everything else (source, docker-compose.prod.yml, Maroik.Crontab, Maroik.DeployOps) is in the
#          repository, so it is not backed up.
#
# How to restore (as the account that will own the clone, on a fresh server or after `mv Maroik Maroik.old`):
#   git clone https://github.com/IkhyeonJo/Maroik.git Maroik
#   tar xJf Maroik-Backup-YYYY-MM-DD-HH-MM-SS.tar.xz --strip-components=1 -C Maroik
#   cd Maroik && bash Maroik.DeployOps/Deploy.sh
#
#   The archive has the same layout as the clone, so extracting it puts the three items exactly where
#   Deploy.sh's preflight check looks for them. Run Deploy.sh without sudo.
# =============================================================================

set -e

# Configuration
# The clone is the folder above this script, wherever it was put.
MAROIK_ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="$MAROIK_ROOT_DIR/.env.prod"

# Server-only files copied as-is from $MAROIK_ROOT_DIR (the database dump and the uploads are handled below)
PRIVATE_FILES=(
    ".env.prod"
)
DB_DUMP_PATH="Maroik.DB/PostgreSQL/SQL_Init_Script/Production/Init.sql"
UPLOAD_PATH="Maroik.FileStorage/upload"

log() {
    echo "[$1] $(date '+%Y-%m-%d %H:%M:%S') - $2"
}

# Check .env.prod file exists
if [ ! -f "$ENV_FILE" ]; then
    log ERROR ".env.prod file not found: $ENV_FILE"
    exit 1
fi

# Read configuration from .env.prod
POSTGRES_USER=$(grep "^POSTGRES_USER=" "$ENV_FILE" | cut -d '=' -f2)
POSTGRES_PASSWORD=$(grep "^POSTGRES_PASSWORD=" "$ENV_FILE" | cut -d '=' -f2)
POSTGRES_DB=$(grep "^POSTGRES_DB=" "$ENV_FILE" | cut -d '=' -f2)

# Set defaults
POSTGRES_USER="${POSTGRES_USER:-postgres}"
POSTGRES_DB="${POSTGRES_DB:-Maroik}"

# Local backup folder: the layout above is built in Maroik-Backup next to the clone, then compressed
# to Maroik-Backup-YYYY-MM-DD-HH-MM-SS.tar.xz in the same folder.
# Locally only the latest .tar.xz is kept (the build folder is removed after compression).
# It sits next to the Maroik folder (not inside it), so it is never part of the
# Maroik checkout or its docker build context.
WORK_DIR="$(dirname "$MAROIK_ROOT_DIR")"
STAGING_NAME="Maroik-Backup"
STAGING_DIR="$WORK_DIR/$STAGING_NAME"
BACKUP_NAME="$STAGING_NAME-$(date '+%Y-%m-%d-%H-%M-%S')"
BACKUP_FILE="$WORK_DIR/${BACKUP_NAME}.tar.xz"

# Clean up a build folder left by an interrupted run
sudo rm -rf "$STAGING_DIR"

mkdir -p "$STAGING_DIR"

# Step 1: Copy the server-only files
log INFO "Copying .env.prod..."
for FILE in "${PRIVATE_FILES[@]}"; do
    if [ -f "$MAROIK_ROOT_DIR/$FILE" ]; then
        mkdir -p "$STAGING_DIR/$(dirname "$FILE")"
        cp -p "$MAROIK_ROOT_DIR/$FILE" "$STAGING_DIR/$FILE"
    else
        log WARNING "File not found, skipped: $MAROIK_ROOT_DIR/$FILE"
    fi
done

# Step 2: Dump database to Init.sql
log INFO "Dumping PostgreSQL database..."
mkdir -p "$STAGING_DIR/$(dirname "$DB_DUMP_PATH")"

# Escape special characters in password
POSTGRES_PASSWORD_ESCAPED=$(echo "$POSTGRES_PASSWORD" | sed 's/!/\\!/g' | sed 's/@/\\@/g')

if ! sudo docker exec -i Maroik.PostgreSQL /bin/bash -c \
    "PGPASSWORD='${POSTGRES_PASSWORD_ESCAPED}' pg_dump --username ${POSTGRES_USER} \"${POSTGRES_DB}\"" \
    > "$STAGING_DIR/$DB_DUMP_PATH"; then
    log ERROR "Database dump failed"
    sudo rm -rf "$STAGING_DIR"
    exit 1
fi
log SUCCESS "Database dump completed ($(du -h "$STAGING_DIR/$DB_DUMP_PATH" | cut -f1))"

# Step 3: Copy upload files
# Maroik.FileStorage:/app/upload is a bind mount of this host folder (docker-compose.prod.yml),
# so read it directly; the running container and the source folder are never modified.
log INFO "Copying FileStorage upload files..."
mkdir -p "$STAGING_DIR/$(dirname "$UPLOAD_PATH")"
if [ -d "$MAROIK_ROOT_DIR/$UPLOAD_PATH" ]; then
    sudo cp -a "$MAROIK_ROOT_DIR/$UPLOAD_PATH" "$STAGING_DIR/$UPLOAD_PATH"
    log SUCCESS "FileStorage upload files copied"
else
    log WARNING "FileStorage upload directory not found: $MAROIK_ROOT_DIR/$UPLOAD_PATH"
fi

# Step 4: Archive (lowest CPU/IO priority so the running services are not slowed down)
log INFO "Creating backup archive..."
# The folder inside the archive gets the same timestamped name as the archive itself
sudo nice -n 19 ionice -c3 tar cfJ "$BACKUP_FILE" \
    --transform "s,^$STAGING_NAME,$BACKUP_NAME," \
    -C "$WORK_DIR" "$STAGING_NAME"
sudo rm -rf "$STAGING_DIR"

log SUCCESS "Backup archive created: $BACKUP_FILE ($(du -h "$BACKUP_FILE" | cut -f1))"

# Keep only the latest archive locally: remove older ones now that the new one exists
find "$WORK_DIR" -maxdepth 1 -type f -name "Maroik-Backup-*.tar.xz" ! -name "$(basename "$BACKUP_FILE")" -delete

log INFO "Backup script completed"
