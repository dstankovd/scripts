#!/bin/bash

DEST_SSH_USER="root"
DEST_SSH_HOST="..."

DEST_VAULT_ADDR="http://127.0.0.1:8200"
DEST_VAULT_TOKEN="hvs...."

ENGINES=("secret-engine-1" "secret-engine-2" "secret-engine-3")

INPUT_DIR="./vault_exports"

echo "=================================================="
echo "Starting Secret Engine Import to $DEST_SSH_HOST"
echo "=================================================="

for engine in "${ENGINES[@]}"; do
    safe_name=$(echo "$engine" | tr '/' '_')
    local_file="${INPUT_DIR}/${safe_name}.json"
    remote_tmp_file="/tmp/vault_import_${safe_name}.json"
    
    if [ ! -f "$local_file" ]; then
        echo " Skipping [ $engine ]: Local file $local_file not found."
        continue
    fi
    
    echo " -> Processing [ $engine ]..."

    echo "    Piping backup file to remote destination VM..."
    if ! scp "$local_file" "${DEST_SSH_USER}@[${DEST_SSH_HOST}]:${remote_tmp_file}" &>/dev/null; then
        echo "    FAILED: Unable to transfer JSON file to destination VM via SCP."
        continue
    fi

    ssh "${DEST_SSH_USER}@${DEST_SSH_HOST}" \
        "VAULT_ADDR='${DEST_VAULT_ADDR}' VAULT_TOKEN='${DEST_VAULT_TOKEN}' bash -s" "$engine" "$safe_name" << 'EOF'
        
        engine="$1"
        safe_name="$2"
        tmp_file="/tmp/vault_import_${safe_name}.json"

        engine_path_slash="${engine}/"
        is_enabled=$(vault secrets list -format=json | jq -r --arg p "$engine_path_slash" 'has($p)')
        
        if [ "$is_enabled" != "true" ]; then
            echo "    Engine '${engine}/' is disabled. Enabling it now as kv-v2..."
            if ! vault secrets enable -path="$engine" kv-v2 &>/dev/null; then
                echo "    ERROR: Failed to enable secret engine at '${engine}'" >&2
                rm -f "$tmp_file"
                exit 1
            fi
        else
            echo "    Engine '${engine}/' is already enabled. Proceeding..."
        fi

        # Import keys
        success_count=0
        failed_count=0
        
        while read -r key; do
            [ -z "$key" ] && continue
            
            # Extract the raw payload for the specific key out of the JSON structure
            payload=$(jq -c --arg k "$key" '.[$k]' "$tmp_file" 2>/dev/null)
            
            # Write the secret back into the new Vault
            if echo "$payload" | vault kv put "${engine}/${key}" - &>/dev/null; then
                ((success_count++))
            else
                echo "    Failed writing: ${engine}/${key}" >&2
                ((failed_count++))
            fi
        done < <(jq -r 'keys[]' "$tmp_file" 2>/dev/null)

        # Cleanup remote temporary file
        rm -f "$tmp_file"
        
        echo "    SUCCESS: Imported $success_count keys. (Failures: $failed_count)"
EOF

done

echo "=================================================="
echo "Import Finished!"
echo "=================================================="
