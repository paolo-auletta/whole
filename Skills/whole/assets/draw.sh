#!/bin/sh
# Puts the drawing lines from standard input under visuals.html, in a private file, and prints how to show it in this chat.
# `</` and `<!` are escaped, so a file's name can't end the script. A mistake in the lines is reported here, before anyone
# sees an empty page.
set -e
umask 077
# Named, as mktemp alone ignores TMPDIR, often the only folder a sandbox leaves open.
temporary="${TMPDIR:-/tmp}"
folder="$(mktemp -d "${temporary%/}/whole.XXXXXXXX" 2>/dev/null || mktemp -d /tmp/whole.XXXXXXXX)"
trap 'rm -rf "$folder"' EXIT
{ cat "$(dirname "$0")/visuals.html"; echo '<script>'; sed 's#<\([/!]\)#<\\\1#g'; printf '\n</script>\n'; } > "$folder/whole.html"
jsc=/System/Library/Frameworks/JavaScriptCore.framework/Versions/Current/Helpers/jsc
if [ -x "$jsc" ]; then
  sed -n '/^<script>$/,/^<\/script>$/p' "$folder/whole.html" | sed '/^<\/*script>$/d' > "$folder/check.js"
  if ! mistake="$("$jsc" -e 'var drawn = 0, innerWidth = 728, addEventListener = () => {}, document = { getElementById: () => ({ insertAdjacentHTML() { drawn++ } }) }' \
    "$folder/check.js" -e 'if (!drawn) throw Error("Nothing was drawn: call show(…)")' 2>&1)"; then
    echo "Not drawn. Fix the lines and run this again: $(echo "$mistake" | head -1)" >&2
    exit 1
  fi
  rm "$folder/check.js"
else
  echo "The lines weren't checked here. Look at the page before you show it, for example with html_preview." >&2
fi

# Which chat this is. An agent started by another one inherits its variables, so with two answers it could be either: then
# nothing is saved in a chat's folder, and the step below fits any chat.
page="$folder/whole.html" name="whole-$(date +%H%M%S)-$$.html" chat="" saved="" visuals=""
claude="${CLAUDECODE:-}${CLAUDE_CODE_ENTRYPOINT:-}"
for found in "${CODEX_THREAD_ID:+codex}" "${ANTIGRAVITY_CONVERSATION_ID:+antigravity}" "${OPENCODE_SESSION_ID:+opencode}" "${claude:+claude}"; do
  [ -z "$found" ] || chat="${chat:+several-}$found"
done

# save FOLDER ID: a new file in that chat's own folder, from standard input. It fails when the folder isn't there.
save() {
  case "$2" in ""|*[!A-Za-z0-9_-]*) return 1;; esac
  [ -n "$1" ] && [ -d "$1/$2" ] && (set -C; cat > "$1/$2/$name") 2>/dev/null && saved="$1/$2/$name"
}
# An image, for chats that show no pages: a link to a page would open its code. Without one, the page has to do.
picture() {
  if /usr/bin/osascript -l JavaScript "$(dirname "$0")/picture.js" "$page" "$folder/whole.png" >/dev/null 2>&1
  then echo "$folder/whole.png"; else echo "$page"; fi
}
escaped() { printf %s "$1" | sed 's/%/%25/g; s/ /%20/g; s/"/%22/g; s/#/%23/g; s/?/%3F/g; s/(/%28/g; s/)/%29/g; s/</%3C/g; s/>/%3E/g'; }
link() { printf 'file://%s' "$(escaped "$1")"; }

case "$chat" in
codex)
  # The app makes a folder for each chat's pages, which its terminal and T3 Code don't. It takes the inside of a page.
  for day in "${CODEX_HOME:-$HOME/.codex}/visualizations"/*/*/*; do
    [ ! -d "$day/$CODEX_THREAD_ID" ] || visuals="$day"
  done
  sed '/^<!doctype html>$/d; /^<meta /d' "$page" > "$folder/inside.html"
  save "$visuals" "$CODEX_THREAD_ID" < "$folder/inside.html" || chat=""
  rm "$folder/inside.html";;
antigravity) save "${ANTIGRAVITY_APP_DATA_DIR:+$ANTIGRAVITY_APP_DATA_DIR/brain}" "$ANTIGRAVITY_CONVERSATION_ID" < "$page" || chat="";;
esac
[ -n "$saved" ] || trap - EXIT # The page stays only where nothing else holds it.

copy="copy this line exactly, on its own, into your answer, before the text:"
case "$chat" in
codex)
  printf 'Drawn. To show it, %s\n\356\210\200visualize\356\210\202{"path":"%s"}\356\210\201\n' "$copy" "$(printf %s "$saved" | sed 's/[\\"]/\\&/g')";;
antigravity)
  printf 'Drawn. To show it, %s\n<agent-embed src="%s"></agent-embed>\n' "$copy" "$(link "$saved")"
  printf 'Only if you have an html_render tool, give it %s instead.\n' "$saved";;
opencode)
  # OpenCode 2. The same chat can be open in its window, which shows the image, and in a terminal, which doesn't.
  picture="$(picture)"
  case "$picture" in
  *.png)
    printf 'Drawn. To show it, %s\n![Whole](%s)\n' "$copy" "$(escaped "$picture")"
    printf 'Put the main numbers in the text too, as a terminal shows only that, and the names and sizes in the outer rings of a folder, which the image leaves out. Only if you have an html_render tool, give it %s instead.\n' "$page";;
  *) printf 'No image could be made, so give the whole answer in text. Only if you have an html_render tool, give it %s.\n' "$page";;
  esac;;
*)
  if [ "$chat-${CLAUDE_CODE_ENTRYPOINT:-}" = claude-claude-desktop ]; then
    printf 'Drawn: %s\nTo show it, read that file and pass all of it, unchanged, as widget_code to the show_widget tool. It is often not loaded: search your deferred tools.\n' "$page"
  else
    printf 'Drawn: %s\nTo show it, call the tool that shows HTML inside this chat, never one that uploads it or makes a web link. In T3 Code: html_render({ path, title, height: 400 }).\n' "$page"
    printf 'It is often not loaded: search your deferred tools, or in Codex check ALL_TOOLS for html_render and call it from tools.\n'
  fi
  printf 'Only without such a tool, give the whole answer in text and end it with this link: [See it as a picture](%s)\n' "$(link "$(picture)")";;
esac
