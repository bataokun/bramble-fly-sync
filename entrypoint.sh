#!/bin/bash
# Bramble sync: relay + mailbox are the main processes.
# cloudflared is a side process: it starts only when TUNNEL_TOKEN is
# present, and its failure never takes the app processes down. If an
# app process dies, the container exits so Fly restarts it cleanly
# instead of limping on with one half dead.
set -u

mkdir -p /data
chown node:node /data

# --- Side process: cloudflared (only with a tunnel token) ---
# The tunnel is the only ingress, so keep retrying instead of
# exiting the container when cloudflared fails.
cf_pid=""
if [ -n "${TUNNEL_TOKEN:-}" ]; then
	# cloudflared reads TUNNEL_TOKEN from its environment; passing it
	# via --token would expose it in /proc/<pid>/cmdline to the node
	# user. The subshell keeps its own copy for restarts; the parent
	# unsets it below so nothing else inherits it.
	(
		while true; do
			cloudflared tunnel --no-autoupdate run
			echo "entrypoint: cloudflared exited, restarting in 5s" >&2
			sleep 5
		done
	) &
	cf_pid=$!
	unset TUNNEL_TOKEN
else
	echo "entrypoint: TUNNEL_TOKEN unset, cloudflared skipped" >&2
fi

# --- Main processes ---
pids=()
cleanup() {
	trap - TERM INT
	kill "${pids[@]}" 2>/dev/null
	[ -n "$cf_pid" ] && kill "$cf_pid" 2>/dev/null
	wait 2>/dev/null
	exit 0
}
trap cleanup TERM INT

# Each app process gets only its own token: strip the tunnel token
# (already unset above; -u is belt-and-braces) and the other app's
# token, so a compromise of one process cannot leak the rest.
runuser -u node -- env -u TUNNEL_TOKEN -u MAILBOX_TOKEN PORT=7400 node /app/relay/relay.mjs &
pids+=($!)

runuser -u node -- env -u TUNNEL_TOKEN -u RELAY_TOKEN PORT=7401 node /app/services/mailbox/src/node/bin.ts &
pids+=($!)

wait -n "${pids[@]}"
code=$?
echo "entrypoint: an app process exited (code $code), shutting down" >&2
kill "${pids[@]}" 2>/dev/null
[ -n "$cf_pid" ] && kill "$cf_pid" 2>/dev/null
wait 2>/dev/null
exit "$code"
