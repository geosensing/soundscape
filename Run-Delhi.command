#!/bin/zsh
# Double-click in Finder to start or resume the paid Delhi meter run.
set -eu
set -o pipefail
cd "${0:A:h}"
umask 077
out=data/annotations/models
mkdir -p "$out"
python=/opt/homebrew/bin/python3

if [[ ${1:-} == --dry-run ]]; then
    exec "$python" scripts/delhi_batch.py
fi
if (( $# )); then
    print -u2 'Only --dry-run is supported.'
    exit 2
fi
if [[ -z ${OPENAI_API_KEY:-} ]]; then
    print -u2 'No OPENAI_API_KEY in this Terminal session. No images sent.'
    exit 1
fi
if ! /usr/bin/curl -sS --connect-timeout 10 --max-time 20 -o /dev/null \
    -w '%{http_code}' https://api.openai.com/v1/models | grep -Eqx '200|401'; then
    print -u2 'Could not verify the OpenAI API connection. No images sent.'
    exit 1
fi
print 'Starting Delhi meter readings. Mini first, $40 local limit.'
print "Keep this window open. Progress log: $PWD/$out/run.log"
/usr/bin/caffeinate -i "$python" -u scripts/delhi_batch.py --submit --production \
    2>&1 | /usr/bin/tee -a "$out/run.log"
print "Completed: $PWD/$out/openai.json"
