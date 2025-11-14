#!/usr/bin/env bash

connections=(
  "Riley|front end|100.83.8.45|9101"
  "Justin|database|100.65.92.116|9101"
  "Min|messenger|100.111.184.25|9101"
  "Peter|backend 1|100.88.178.106|9101"
  "Tom|backend 2|100.66.193.61|9101"
)

for t in "${connections[@]}"; do
  IFS='|' read -r name role ip port <<<"$t"
  echo "-- $name ($role) $ip:$port"

  if nc -z -w 3 "$ip" "$port" >/dev/null 2>&1; then
    reply="$({ printf "status\n"; sleep 0.1; } | nc -w 4 -N "$ip" "$port" 2>/dev/null)"
    [[ -n "$reply" ]] && echo "$reply" || echo "(Connected, no reply)"
  else
    echo "Offline: $name ($ip:$port)"
  fi
  echo
done
