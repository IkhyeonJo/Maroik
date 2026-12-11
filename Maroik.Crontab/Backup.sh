#!/bin/bash

# =============================================================================
# Maroik Backup Script
# =============================================================================
# Purpose: Collect the server-only data — the three things the Maroik repository does not carry — and
#          archive them as Maroik-Backup-YYYY-MM-DD-HH-MM-SS.tar.xz next to the clone (in its parent folder),
#          then upload that archive to the root of the Cloudflare R2 bucket R2_BUCKET (curl, S3 API).
#          How long R2 keeps the archives is the bucket's Object Lifecycle rule (Cloudflare dashboard), not this script's:
#          it never deletes anything in the bucket, so the R2 API token needs only "Object Read & Write" on it.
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
#   (download the newest Maroik-Backup-YYYY-MM-DD-HH-MM-SS.tar.xz from the R2 bucket first, e.g. in the Cloudflare dashboard)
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
# Cloudflare R2 (R2 > Manage API tokens): the account ID names the endpoint, the token's key pair signs the upload.
r2_value() { grep "^$1=" "$ENV_FILE" | head -1 | cut -d '=' -f2- | tr -d '\r'; }
R2_ACCOUNT_ID=$(r2_value R2_ACCOUNT_ID)
R2_ACCESS_KEY_ID=$(r2_value R2_ACCESS_KEY_ID)
R2_SECRET_ACCESS_KEY=$(r2_value R2_SECRET_ACCESS_KEY)
R2_BUCKET=$(r2_value R2_BUCKET)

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

# Step 5: Upload to Cloudflare R2. A failure ends the run with an error; the local archive stays either way.
log INFO "Uploading backup to Cloudflare R2 (bucket $R2_BUCKET)..."

if [ -z "$R2_ACCOUNT_ID" ] || [ -z "$R2_ACCESS_KEY_ID" ] || [ -z "$R2_SECRET_ACCESS_KEY" ] || [ -z "$R2_BUCKET" ]; then
    log ERROR "R2_ACCOUNT_ID, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY or R2_BUCKET is empty in .env.prod; not uploaded"
    echo "[INFO] Local backup kept at: $BACKUP_FILE"
    exit 1
fi

# One S3 PutObject with curl's own SigV4 signing (curl 7.75+; region "auto", as R2 wants). A single PUT takes up to 5 GB, and
# an archive is a few hundred MB. The key pair goes to curl as a config read from stdin (`-K -`, written by the printf
# builtin), so it never shows on a command line (`ps`). x-amz-content-sha256 is signed too, so R2 refuses a body that
# arrived different from the archive. --retry repeats a PUT that failed on the way (the same object, so it is safe).
R2_URL="https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com/${R2_BUCKET}/$(basename "$BACKUP_FILE")"
BACKUP_SHA256=$(sha256sum "$BACKUP_FILE" | cut -d ' ' -f1)
if printf 'user = "%s:%s"\n' "$R2_ACCESS_KEY_ID" "$R2_SECRET_ACCESS_KEY" \
   | nice -n 19 ionice -c3 curl -K - --silent --show-error --fail --retry 3 \
       --aws-sigv4 "aws:amz:auto:s3" \
       -H "x-amz-content-sha256: $BACKUP_SHA256" \
       --upload-file "$BACKUP_FILE" "$R2_URL" > /dev/null; then
    log SUCCESS "Backup uploaded to R2: $R2_BUCKET/$(basename "$BACKUP_FILE")"
else
    log ERROR "Upload to R2 failed"
    echo "[INFO] Local backup kept at: $BACKUP_FILE"
    exit 1
fi

log INFO "Backup script completed"
