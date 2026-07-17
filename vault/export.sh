#!/bin/bash

DEST_SSH_USER="root"
DEST_SSH_HOST="..."

DEST_VAULT_ADDR="http://127.0.0.1:8200"
DEST_VAULT_TOKEN="hvs...."

ENGINES=("secret-engine-1" "secret-engine-2" "secret-engine-3")

mkdir -p "$OUTPUT_DIR"

echo "=================================================="
echo "Starting Secret Engine Export from $SOURCE_SSH_HOST"
echo "=================================================="

for engine in "${ENGINES[@]}"; do
    safe_name=$(echo "$engine" | tr '/' '_')
    output_file="${OUTPUT_DIR}/${safe_name}.json"
    
    echo " -> Exporting: [ $engine ] ... "
    
    ssh "${SOURCE_SSH_USER}@${SOURCE_SSH_HOST}" \
        "VAULT_ADDR='${SOURCE_VAULT_ADDR}' VAULT_TOKEN='${SOURCE_VAULT_TOKEN}' bash -s" "$engine" << 'EOF' > "$output_file"
        
        engine="$1"

        # 2. Define recursive key listing function
        list_keys() {
            local mount="$1"
            local path="$2"
            local keys
            keys=$(vault kv list -format=json "${mount}/${path}" 2>/dev/null | jq -r '.[]' 2>/dev/null)
            for key in $keys; do
                if [[ "$key" == */ ]]; then
                    list_keys "$mount" "${path}${key}"
                else
                    echo "${path}${key}"
                fi
            done
        }

        json_output="{}"
        has_keys=false

        while read -r key; do
            [ -z "$key" ] && continue
            has_keys=true
            
            raw_payload=$(vault kv get -format=json "${engine}/${key}" 2>/dev/null)
            if [ -n "$raw_payload" ]; then
                # Dynamically detect if KV is version 2 or version 1
                is_v2=$(echo "$raw_payload" | jq 'has("data") and (.data | has("data"))' 2>/dev/null)
                if [ "$is_v2" = "true" ]; then
                    payload=$(echo "$raw_payload" | jq '.data.data' 2>/dev/null)
                else
                    payload=$(echo "$raw_payload" | jq '.data' 2>/dev/null)
                fi
                
                # Merge current key's payload into the main JSON accumulator
                json_output=$(echo "$json_output" | jq --arg key "$key" --argjson val "$payload" '.[$key] = $val' 2>/dev/null)
            fi
        done < <(list_keys "$engine" "")

        # 4. Return results
        if [ "$has_keys" = "false" ]; then
            echo "Warning: No keys found or engine does not exist for path '$engine'." >&2
            echo "{}"
            exit 0
        fi

        # Send the final combined JSON structure to stdout (which is captured by the jump server)
        echo "$json_output"
EOF

    if [ $? -eq 0 ] && [ -s "$output_file" ] && jq empty "$output_file" 2>/dev/null; then
        echo "    SUCCESS: Saved to $output_file"
    else
        echo "    FAILED: Check the remote server logs or permissions."
        rm -f "$output_file"
    fi
done

echo "=================================================="
echo "Export Completed! Files saved in: $OUTPUT_DIR"
echo "=================================================="
