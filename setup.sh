#!/bin/bash -i
# Used to setup work on the local machine.

if [ -z "$workspace" ]; then 
  export workspace=`sawfish-client -e current-workspace`
fi

export PROJECT="polytope"
export FIREBASE_PROJECT="polytope-7d78f"
export TODO_URL="https://docs.google.com/document/d/19ESr9TL-pdcFNEsN7CH6jGBd29GVWtpy7y3GxRuSSrI/edit?tab=t.u9rv3q46yjb"

export FLUTTER_PORT=$(find-port.py)
echo "Using port $FLUTTER_PORT"

if [ `hostname -s` == "raven" ]; then
  echo "Starting local emacs:"
  export USE_DESKTOP=$workspace
  emacs-maybe-client -n -3 plan.md lib/main.dart
  if ! tmux has-session -t "$PROJECT" 2>/dev/null; then
    tmux new-session -d -s "$PROJECT" -n "gemini" -c "$PWD" \
      "agy-rc \"$(hostname -s)-$PROJECT\" \"$PROJECT - CLI\""
  fi
  hot-key-start -w $workspace 5 urxvt -geometry 100x84-0+25 -e tmux attach -t "$PROJECT"
else
  echo "Starting remote tmux:"
  export REMOTE=personal
  ssh-remote start-tmux-in-dir published/$PROJECT $PROJECT
  ~/setup/setup-ssh-jeeves.sh --no-remember $PROJECT
fi

echo "export FLUTTER_PORT=$FLUTTER_PORT" > .env
echo "alias fix_port=\"adb reverse tcp:$FLUTTER_PORT tcp:$FLUTTER_PORT\"" >> .env

chrome-hot-key -n personal -w $workspace -g 900x900+50+50 8 \
  "http://localhost:${LISTENER_PORT:-10236}/connect/polytope/0"

chrome-hot-key -n personal -w $workspace -g 1200x1000+0+0 9 "http://localhost:$FLUTTER_PORT"

chrome-hot-key -n personal -w $workspace -g 980x1010-0+0 0 \
  "https://console.firebase.google.com/u/0/project/$FIREBASE_PROJECT/overview"

chrome-hot-key -n personal -w $workspace -g 950x1000+100+0 t \
  "$TODO_URL"
