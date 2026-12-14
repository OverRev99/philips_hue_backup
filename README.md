# hue-backup

A Bash script to back up and restore the configuration of a Philips Hue bridge through its local REST API (API v1).

Author: dbembibre

## What it backs up

Running `backup` saves the full bridge datastore and one JSON file per section:

- `config`: bridge name and timezone
- `lights`: light names and states
- `groups`: rooms, zones and light groups
- `scenes`: scenes and the stored state of each light
- `rules`: automation rules
- `schedules`: schedules (alarms and timers)
- `sensors`: sensor names

## What it restores

`restore` writes these values back to the bridge using the **same resource IDs**. It is meant for restoring a bridge that is still the same physical bridge.

- Resources that no longer exist on the bridge (for example, a deleted scene) are **not recreated**. They are listed as `omitted`.
- Group 0 (the built-in "all lights" group) is never modified.
- Fields the API does not allow you to change are skipped.
- A backup from a different bridge is rejected (the script compares `bridgeid`).

## Requirements

- Bash
- `curl`
- `jq`
- A Hue bridge on your local network and an API key (username) authorized for it

## Getting an API key

If you do not have one yet, press the link button on the bridge and create a user with the API. See the [Hue API documentation](https://developers.meethue.com/) for details.

Scan your network to retrieve the Hue IP. For example your ip is: 192.168.1.58 and execute in a browser: http://192.168.1.58/api/newdeveloper 

An alternative is to load the debug cli of the bridge:

The alternative is to load de API DEBUG Toll of Hue  http://192.168.1.58/debug/clip.html and once loaded type /api/newdeveloper in the URL fill and click GET to retrieve you key.

Other alternative is 

## Configuration

Set the bridge address and API key either as environment variables or in a config file.

Config file (recommended):

```bash
mkdir -p ~/.config
cat > ~/.config/hue-backup.env <<'EOF'
HUE_HOST=192.168.1.58
HUE_KEY=your_api_key
EOF
chmod 600 ~/.config/hue-backup.env
```

Environment variables also work, and they take precedence over the file:

```bash
export HUE_HOST=192.168.1.58
export HUE_KEY=your_api_key
```

You can point to another config file with `HUE_CONFIG=/path/to/file`.

## Usage

```bash
# Make the script executable (first time only)
chmod +x hue-backup.sh

# Back up to a new timestamped folder
./hue-backup.sh backup

# Back up to a specific folder
./hue-backup.sh backup ./my-backup

# Dry run: show what a restore would do, change nothing
./hue-backup.sh restore ./my-backup/full.json

# Apply the restore (asks you to type YES to confirm)
./hue-backup.sh restore ./my-backup/full.json --apply
```

Always run a dry run before `--apply`.

## Security

- **Backups contain secrets.** `full.json` includes the bridge's authorized API keys. Keep backups out of public repositories and shared folders.
- The script creates backup files readable only by your user (`umask 077`).
- Do not commit your `hue-backup.env` file or any backup folder. Add them to `.gitignore`:

```gitignore
hue-backup*/
*.env
```

## Troubleshooting

- `unexpected response from the bridge`: check `HUE_HOST` and `HUE_KEY`. The bridge returns an error for an unknown key.
- `cannot connect`: check that the bridge IP is reachable from your machine.
- `the backup is from another bridge`: restore only to the bridge the backup came from.
- `omitted`: the resource was deleted from the bridge after the backup. It must be recreated manually.

## License

MIT License. See [LICENSE](LICENSE) for details.
