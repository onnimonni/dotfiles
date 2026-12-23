{ pkgs, username, ... }:
let
  fishLoginShell = pkgs.writeShellScriptBin "fish-login-shell" ''
    real_fish=${pkgs.fish}/bin/fish
    login_flag=""

    case "$(basename "$0")" in
      -*)
        login_flag="--login"
        ;;
    esac

    if [ -t 0 ] && [ -t 1 ]; then
      if [ -n "$login_flag" ] && [ "$#" -eq 0 ]; then
        exec "$real_fish" "$login_flag"
      fi
      exec "$real_fish" "$@"
    fi

    if [ -n "$login_flag" ] && [ "$#" -eq 0 ]; then
      exec /bin/bash "$login_flag"
    fi
    exec /bin/bash "$@"
  '';
in
{
  # Register fish as a valid login shell
  environment.shells = [ fishLoginShell ];

  # Set fish as login shell via dscl directly. Using users.knownUsers +
  # users.users.shell requires hardcoding uid which varies per machine.
  # NOTE: nix-darwin only runs preActivation/extraActivation/postActivation,
  # custom names are silently ignored.
  system.activationScripts.postActivation.text = ''
    current_shell=$(dscl . -read /Users/${username} UserShell 2>/dev/null | awk '{print $2}')
    fish_path="${fishLoginShell}/bin/fish-login-shell"
    if [ "$current_shell" != "$fish_path" ]; then
      echo "Setting login shell to fish for ${username}..."
      dscl . -create /Users/${username} UserShell "$fish_path"
    fi
  '';

  # Recommended shell split:
  # interactive humans -> fish
  # non-interactive shell entry -> bash
  programs.bash = {
    enable = true;
    interactiveShellInit = ''
      parent_command="$(/bin/ps -o comm= -p "$PPID" 2>/dev/null || true)"
      if [[ "$parent_command" != "fish" && "$parent_command" != */fish \
            && -z ''${BASH_EXECUTION_STRING-} \
            && -z ''${DEVENV_PROFILE-} \
            && -z ''${IN_NIX_SHELL-} ]]; then
        shopt -q login_shell && LOGIN_OPTION='--login' || LOGIN_OPTION=""
        exec ${fishLoginShell}/bin/fish-login-shell $LOGIN_OPTION
      fi
    '';
  };

  # This disables annoying message when opening a new terminal:
  # Last login: Sun May 25 21:52:09 on ttys009
  home-manager.users.${username} = {
    home.file = {
      ".hushlogin".text = ''
        # Disables last login from appearing in Terminal
      '';

      # Repair PATH when nix-darwin's environment was skipped.
      #
      # /etc/fish/nixos-env-preinit.fish only sources set-environment when
      # __NIX_DARWIN_SET_ENVIRONMENT_DONE is unset. GUI apps launched from a
      # process that already had it exported (e.g. Terminal.app opened from a
      # devenv/agent shell) inherit the flag but not the PATH, so fish starts
      # with a bare /usr/bin:/bin -> no grc, no sysctl, no nix tools.
      #
      # Lives in ~/.config/fish/conf.d so it runs before the vendor conf.d
      # snippets (grc/z/forgit) that probe for their binaries.
      ".config/fish/conf.d/00-nix-path.fish".text = ''
        if not contains -- /run/current-system/sw/bin $PATH
            fish_add_path --path --global --prepend \
                $HOME/.nix-profile/bin \
                /run/current-system/sw/bin \
                /nix/var/nix/profiles/default/bin \
                /usr/local/bin /usr/bin /bin /usr/sbin /sbin
        end
      '';

      # Ghostty terminal config
      ".config/ghostty/config".text = ''
        command = ${fishLoginShell}/bin/fish-login-shell

        font-family = JetBrains Mono
        font-size = 14

        window-padding-x = 8
        window-padding-y = 8
        macos-titlebar-style = hidden

        theme = light:dotfiles-light,dark:dotfiles-dark
        cursor-style-blink = false
        confirm-close-surface = false
        scrollback-limit = 1000
        mouse-hide-while-typing = true
      '';

      # Ghostty light theme (extracted from iTerm2 profile)
      ".config/ghostty/themes/dotfiles-light".text = ''
        palette = 0=#14191e
        palette = 1=#b43c2a
        palette = 2=#00c200
        palette = 3=#c7c400
        palette = 4=#2744c8
        palette = 5=#c040be
        palette = 6=#00c5c7
        palette = 7=#c7c7c7
        palette = 8=#686868
        palette = 9=#dd7975
        palette = 10=#58e790
        palette = 11=#ece100
        palette = 12=#a7abf2
        palette = 13=#e17ee1
        palette = 14=#60fdff
        palette = 15=#ffffff
        background = #fafafa
        foreground = #101010
        cursor-color = #000000
        cursor-text = #ffffff
        selection-background = #b3d7ff
        selection-foreground = #000000
      '';

      # Ghostty dark theme (extracted from iTerm2 profile)
      ".config/ghostty/themes/dotfiles-dark".text = ''
        palette = 0=#14191e
        palette = 1=#b43c2a
        palette = 2=#00c200
        palette = 3=#c7c400
        palette = 4=#2744c8
        palette = 5=#c040be
        palette = 6=#00c5c7
        palette = 7=#c7c7c7
        palette = 8=#686868
        palette = 9=#dd7975
        palette = 10=#58e790
        palette = 11=#ece100
        palette = 12=#a7abf2
        palette = 13=#e17ee1
        palette = 14=#60fdff
        palette = 15=#ffffff
        background = #15191f
        foreground = #dcdcdc
        cursor-color = #ffffff
        cursor-text = #000000
        selection-background = #b3d7ff
        selection-foreground = #000000
      '';
    };

    programs.fish = {
      enable = true;
      shellAliases = {
        # Install current config without updating inputs
        install-nix = "sudo darwin-rebuild switch --flake ~/.dotfiles/";
        # Same but skip Homebrew bundle (no cask installs/upgrades) for fast iteration
        install-nix-fast = "sudo sh -c 'touch /var/run/nix-darwin-skip-homebrew; darwin-rebuild switch --flake \"$0\"; rc=$?; rm -f /var/run/nix-darwin-skip-homebrew; exit $rc' ~/.dotfiles/";

        # Reload fish config
        reload-fish = "source ~/.config/fish/config.fish";

        # Prevent overwriting or deleting by accident
        mv = "mv -iv";
        rm = "rm -iv";

        # Directory shortcuts
        d = "cd ~/Downloads";
        dt = "cd ~/Desktop";
        p = "cd ~/Projects";

        # Use container instead of docker
        docker = "container";
        docker-compose = "container compose";
        wpscan = "container run --rm wpscanteam/wpscan";

        # Kill all the tabs in Chrome to free up memory
        # [C] explained: http://www.commandlinefu.com/commands/view/402/exclude-grep-from-your-grepped-output-of-ps-alias-included-in-description
        chromekill = "ps ux | grep '[C]hrome Helper --type=renderer' | grep -v extension-process | tr -s ' ' | cut -d ' ' -f2 | xargs kill";

        # Trim new lines and copy to clipboard
        cb = "tr -d '\\n' | pbcopy";

        # Open files with specific apps
        antigravity = "open -a /Applications/Antigravity.app";
        vlc = "open -a /Applications/VLC.app";

        # Block node/npm — use bun instead
        node = "echo 'Use bun instead of node' >&2; false";
        npm = "echo 'Use bun instead of npm' >&2; false";
        npx = "echo 'Use bunx instead of npx' >&2; false";
      };

      shellInit = ''
        # Ensure Homebrew is on PATH before anything else references it
        fish_add_path --path /opt/homebrew/bin /opt/homebrew/sbin

        # Set default editor
        set -U EDITOR "code"
        set -U KUBE_EDITOR "$EDITOR --wait"
        set -U VISUAL $EDITOR
        set -U HOMEBREW_EDITOR $EDITOR

        # Some builds in MacOs seem to need this
        # Source: https://github.com/smashedtoatoms/asdf-postgres
        set -Ux HOMEBREW_PREFIX /opt/homebrew
        # Note: --no-quarantine was removed in newer Homebrew versions

        # Opt out of query.farm telemetry (DuckDB extension)
        set -gx QUERY_FARM_TELEMETRY_OPT_OUT true

        # Avoid repeated Spotlight auto-indexing during `mas` installs
        set -gx MAS_NO_AUTO_INDEX 1

        # DEVENV_CORES/DEVENV_MAX_JOBS come from environment.variables in
        # devenv.nix (getconf, portable) -- do not duplicate them here.

        # Load secrets file if it exists
        if test -f ~/.secrets.fish
          source ~/.secrets.fish
        end
      '';

      functions = {
        # Functions, not aliases: a multi-line alias puts the appended $argv
        # on its own line -> "The expanded command was empty".
        # Update ALL flake inputs, then install: partial updates
        # (e.g. only nixpkgs) leave inputs like sops-nix pinned to removed
        # builders (buildGo125Module removal broke eval on 2026-10-01)
        update-nix = {
          description = "Update all flake inputs, Claude Code and switch";
          body = ''
            nix flake update --flake ~/.dotfiles
            and ~/.dotfiles/scripts/update-claude-code.sh
            and sudo darwin-rebuild switch --flake ~/.dotfiles/
          '';
        };

        update-all = {
          description = "Update flake inputs, Claude Code, switch, DuckDB extensions";
          body = ''
            nix flake update --flake ~/.dotfiles
            and ~/.dotfiles/scripts/update-claude-code.sh
            and sudo darwin-rebuild switch --flake ~/.dotfiles/
            and duckdb -c "UPDATE EXTENSIONS;"
          '';
        };

        # Force devenv to use BashDialect even when launched from fish.
        # Without this, $SHELL=~/.nix-profile/bin/fish makes devenv launch
        # bash → exec fish, and fish's interactive init (conf.d/nix-env.fish
        # and friends) clobbers the nix store PATH so `mix`/etc. disappear.
        devenv = {
          body = ''
            SHELL=/bin/bash command devenv $argv
          '';
        };

        # Empty the Trash on all mounted volumes and the main HDD.
        # Also, clear Apple's System Logs to improve shell startup speed.
        # Finally, clear download history from quarantine. https://mths.be/bum
        #
        # Globs only expand lazily inside `for`/`set`; as a bare command
        # argument (the old `rm -rf /Volumes/*/.Trashes` alias) fish aborts
        # the whole function when nothing matches.
        emptytrash = {
          description = "Empty Trash on all volumes, clear ASL logs + quarantine history";
          body = ''
            # ~/.Trash is TCC-protected (EPERM even for sudo w/o Full Disk
            # Access); Finder empties it instead.
            osascript -e 'tell application "Finder" to if (count items of trash) > 0 then empty trash' >/dev/null
            for trash in /Volumes/*/.Trashes
              if test -d $trash
                sudo find $trash -mindepth 1 -delete
              end
            end
            if test -d /private/var/log/asl
              sudo find /private/var/log/asl -name '*.asl' -delete
            end
            for db in ~/Library/Preferences/com.apple.LaunchServices.QuarantineEventsV*
              sqlite3 $db 'delete from LSQuarantineEvent'
            end
          '';
        };

        free-up-disk = {
          description = "Free disk: cleanup, rebuild+upgrade, GC, prune old versions";
          # Order: cheap cleanups first (frees space for the upgrade downloads),
          # then `darwin-rebuild switch` (brew autoUpdate+upgrade), then prune
          # what the upgrade left behind (old kegs, old cask versions, downloads).
          #
          # `darwin-rebuild switch` BEFORE `nix-collect-garbage -d` so /etc/static
          # gets repointed at the current-system etc (a GC root) — otherwise GC
          # leaves a dangling /etc/static and breaks Touch ID / GUI-launched
          # zsh / ssh config injection.
          #
          # Fish gotcha used throughout: an unmatched glob as a command argument
          # aborts the function, so globs only appear in `for`/`set`/`count`
          # (which tolerate no matches) and deletions go through `find`.
          body = ''
            set -l before (df -g / | awk 'NR==2 {print $4}')

            # --- Cleanup (before upgrading) ---
            # Unrooted store paths, in background alongside the cleanups below.
            # Keeps all generations, so /etc/static stays rooted (and switch
            # repoints it anyway). Unprivileged: daemon does the deleting.
            set -l nixgc_log (mktemp -t nix-gc)
            nix store gc >$nixgc_log 2>&1 &
            set -l nixgc_pid $last_pid
            brew cleanup --prune=all; or return
            # Prune needs the apiserver; start it if down, stop again after.
            set -l started_container 0
            # Non-fatal: `start` returns before apiserver accepts XPC, so poll
            # until `container list` works; on failure skip, don't abort.
            if not container system status >/dev/null 2>&1
              container system start --disable-kernel-install
              and set started_container 1
            end
            set -l container_ok 0
            for i in (seq 30)
              if container list --quiet >/dev/null 2>&1
                set container_ok 1
                break
              end
              sleep 1
            end
            if test $container_ok -eq 1
              container prune
              container image prune --all
              # Container disks only grow: no TRIM passthrough (FITRIM EPERM in
              # guest), so deleted guest files stay on host. Only fix: recreate.
              set -l croot ~/Library/Application\ Support/com.apple.container/containers
              for c in (container list --quiet)
                set -l host (du -sh $croot/$c | cut -f1 | string trim)
                set -l guest (container exec $c df -h / | tail -1 | awk '{print $3}')
                echo "container $c: host $host vs guest $guest used — recreate to reclaim the gap"
              end
            else
              echo 'WARNING: container apiserver unreachable — skipping container prune'
            end
            if test $started_container -eq 1
              container system stop
            end

            # devenv keeps GC roots per project under .devenv/gc: `shell` is the
            # current env, `shell-N-link` are old generations that pin whole
            # toolchains in /nix/store. Drop old generations everywhere, and all
            # roots for projects whose shell hasn't been rebuilt in 90 days
            # (devenv recreates them on the next `devenv shell`).
            for gc in ~/Projects/*/.devenv/gc ~/Projects/*/*/.devenv/gc
              test -d $gc; or continue
              if test (count (find $gc -maxdepth 1 -name shell -mtime +90)) -gt 0
                echo "devenv: dropping stale GC roots in $gc"
                rm -rf $gc
              else
                find $gc -maxdepth 1 -name 'shell-*-link' -delete
              end
            end

            xcrun simctl delete unavailable 2>/dev/null

            # Cargo target dirs untouched for 30 days (rebuilt on next build)
            for t in ~/Projects/*/target
              test -f (dirname $t)/Cargo.toml; or continue
              if test (count (find $t -mtime -30 -print -quit)) -eq 0
                echo "cargo: removing stale $t ("(du -sh $t | cut -f1)")"
                rm -rf $t
              end
            end

            # Dev tool caches (all regenerable)
            go clean -cache 2>/dev/null
            rm -rf ~/Library/Caches/go-build
            rm -rf ~/Library/Caches/Yarn ~/Library/Caches/mix ~/Library/Caches/pip
            rm -rf ~/Library/Caches/node-gyp ~/Library/Caches/Mozilla.sccache
            rm -rf ~/Library/Caches/pnpm ~/Library/Caches/typescript
            rm -rf ~/Library/Caches/ms-playwright ~/Library/Caches/ms-playwright-go
            rm -rf ~/Library/Caches/ms-playwright-mcp
            rm -rf ~/.cache/uv ~/.cache/zig ~/.cache/vcpkg ~/.cache/puppeteer ~/.cache/nix
            # Electron/Squirrel staged auto-updates (*.ShipIt) — re-downloaded
            # on the next update check.
            find ~/Library/Caches -maxdepth 2 -path '*.ShipIt/*' -prune -exec rm -rf {} +
            # Headless Chrome profile in ~/.cache/trc-chrome: service-worker
            # CacheStorage and the on-device Gemini Nano model grow to >10G and
            # are regenerated. Skip if that Chrome is running.
            if test -d ~/.cache/trc-chrome; and not pgrep -qf trc-chrome
              rm -rf ~/.cache/trc-chrome/Default/{"Service Worker",Cache,"Code Cache",GPUCache}
              rm -rf ~/.cache/trc-chrome/OptGuideOnDeviceModel
            end
            # ~/.Trash is TCC-protected: even sudo gets EPERM without Full Disk
            # Access. Finder can empty it (needs one-time Automation consent).
            osascript -e 'tell application "Finder" to if (count items of trash) > 0 then empty trash' >/dev/null

            wait $nixgc_pid
            echo "nix store gc: "(tail -1 $nixgc_log)
            rm -f $nixgc_log

            # --- Update (brew autoUpdate+upgrade run on activation) ---
            sudo darwin-rebuild switch --flake ~/.dotfiles/; or return

            # --- Cleanup leftovers from the update ---
            # Unprivileged run drops this user's old profile generations; the
            # sudo run is needed for /nix/var/nix/profiles/system-*-link, which
            # otherwise keep every past system closure alive.
            nix-collect-garbage -d; or return
            sudo nix-collect-garbage -d; or return
            if not test -e (readlink -f /etc/static)
              echo 'WARNING: /etc/static dangling — run sudo darwin-rebuild switch'
            end

            # Old kegs + every cached download (incl. the just-installed ones).
            brew autoremove
            brew cleanup --prune=all
            # `brew cleanup` never touches Caskroom/<cask>/<version> dirs; upgrade
            # usually drops the old one, but auto_updates casks and interrupted
            # upgrades leave stale versions behind. Keep only the installed one.
            set -l caskroom (brew --prefix)/Caskroom
            brew list --cask --versions | while read -l token version extra
              # Multiple versions listed or installed dir missing: don't guess.
              test -z "$extra"; and test -d $caskroom/$token/$version; or continue
              for v in $caskroom/$token/*
                test (basename $v) = $version; and continue
                echo "brew: removing stale cask $token "(basename $v)" ("(du -sh $v | cut -f1)")"
                rm -rf $v
              end
            end

            set -l after (df -g / | awk 'NR==2 {print $4}')
            echo "Freed "(math $after - $before)"G — $after G free now."
            echo "Not touched automatically (check by hand):"
            du -sh ~/Downloads ~/Library/Caches/Google/Chrome ~/Library/Caches/com.spotify.client ~/Library/Caches/net.whatsapp.WhatsApp 2>/dev/null
          '';
        };

        cpg = {
          description = "Copy directory excluding .gitignore'd files";
          body = ''
            if test (count $argv) -ne 2
              echo "Usage: cpg <src> <dest>" >&2
              return 1
            end
            rsync -a --filter=':- .gitignore' --exclude='.git' $argv[1]/ $argv[2]/
          '';
        };

        update-to-latest = {
          description = "Updates MacOS, Homebrew & asdf";
          body = ''
            echo "Checking MacOS updates first"
            # Update MacOS
            if softwareupdate -l 2>&1 | grep 'No new software available.'
              echo "Skipping MacOS updates"
            else
              echo "Installing MacOS updates requires sudo and restart"
              sudo softwareupdate --install --all --restart --verbose
            end

            # Homebrew installed stuff
            echo "brew update"
            brew update
            echo "brew upgrade"
            brew upgrade

            # Mise (asdf clone) plugins
            echo "mise (asdf clone) upgrade"
            mise upgrade
          '';
        };

        cdf = {
          description = "Change to directory which is open in Finder";
          body = ''
            if [ -x /usr/bin/osascript ]
              set -l target (osascript -e 'tell application "Finder" to if (count of Finder windows) > 0 then get POSIX path of (target of front Finder window as text)')
              if [ "$target" != "" ]
                cd "$target"; pwd
              else
                echo 'No Finder window found' >&2
              end
            end
          '';
        };

        gemini-cli-help = {
          description = "Query Gemini for CLI help";
          body = ''
            set -l model "gemini-2.0-flash"
            set -l response (http --json "https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent?key=$GEMINI_API_KEY" \
              contents[][parts][][text]="Answer shortly without markdown syntax. Give me a command I can run directly in the MacOS fish terminal to accomplish the following: '$argv'")
            set -l command (echo $response | jq -r '.candidates[0].content.parts[0].text')
            echo "Use this command from your clipboard:"
            echo "\$ $command"
            echo $command | tr -d '\n' | pbcopy
          '';
        };

        gemini-help = {
          description = "Query Gemini for any help";
          body = ''
            set -l model "gemini-2.0-flash"
            set -l response (http --json "https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent?key=$GEMINI_API_KEY" \
              contents[][parts][][text]="Answer shortly without markdown syntax. $argv")
            set -l command (echo $response | jq -r '.candidates[0].content.parts[0].text')
            echo $command
          '';
        };

        wait-port-open = {
          description = "Wait for port to open";
          body = ''
            while not echo '{"hostUp": true}' | nc -w 10 $argv > /dev/null
                sleep 1
            end
          '';
        };

        headers = {
          description = "Print all headers of request (follows redirects, GET not HEAD)";
          body = ''
            curl -LsD - $argv -o /dev/null
          '';
        };

        fdc = {
          description = "Change Finder to current directory";
          body = ''
            if [ -x /usr/bin/osascript ]

              set -lx first_char (echo $argv | cut -c 1)
              if [ "$first_char" != "" ]
                set thePath (pwd)
              else if [ "$first_char" != "/" ]
                set thePath (pwd)/"$argv"
              else
                set thePath "$argv"
              end
              osascript -e 'set myPath to ( POSIX file "'$thePath'" as alias )
              try
                tell application "Finder" to set the (folder of the front window) to myPath
              on error -- no open folder windows
                tell application "Finder" to open myPath
              end try
              tell application "Finder" to activate'
            end
          '';
        };

        typora = {
          description = "Create/open file in Typora";
          body = ''
            if test (count $argv) -eq 0
              echo "Usage: typora <filename>" >&2
              return 1
            end
            touch $argv[1]
            open -a "Typora.app" $argv[1]
          '';
        };

        cp = {
          description = "Copy file to clipboard (1 arg) or cp -iv (2+ args)";
          wraps = "cp";
          body = ''
            if contains -- --help $argv; or contains -- -h $argv
              echo "Usage: cp <file>          - copy file to macOS clipboard"
              echo "       cp <src> <dest>    - cp -iv (safe copy)"
              echo ""
              echo "With one argument: copies the file to the clipboard so you"
              echo "can paste it in Finder (Cmd+V) or terminal (Cmd+V as path)."
              echo "With two or more arguments: runs 'cp -iv'."
              return 0
            end
            if test (count $argv) -eq 1 && not string match -q -- '-*' $argv[1]
              set -l abs_path (realpath $argv[1])
              osascript -l JavaScript -e '
              function run(argv) {
                ObjC.import("AppKit");
                var path = argv[0];
                var pb = $.NSPasteboard.generalPasteboard;
                pb.clearContents;
                pb.setPropertyListForType([path], "NSFilenamesPboardType");
                pb.setStringForType(path, "public.utf8-plain-text");
              }' "$abs_path"
            else
              command cp -iv $argv
            end
          '';
        };

        fish_command_not_found = {
          description = "Autocorrect mistyped commands like code. → code .";
          body = ''
            set -l cmd $argv[1]
            set -l rest $argv[2..-1]

            # Detect trailing dots: e.g. code. → code .  or  cd.. → cd ..
            if string match -qr '.+(\.+)$' -- $cmd
              set -l dots (string match -r '(\.+)$' -- $cmd)[2]
              set -l base (string replace -r '\.+$' "" -- $cmd)
              if type -q $base
                set_color yellow
                echo "I guess you typoed '\$ $base $dots'? You have 1s to cancel by pressing any key"
                set_color normal
                if not read -n 1 -T 1 -P "" -l _discard 2>/dev/null
                  $base $dots $rest
                  return $status
                end
                echo "Cancelled."
                return 127
              end
            end

            echo "fish: Unknown command: $cmd" >&2
            return 127
          '';
        };

        aws-exec = {
          description = "Run command with AWS credentials from SSO/login";
          body = ''
            # Check if -- separator and command provided
            set -l cmd_start 0
            for i in (seq (count $argv))
                if test "$argv[$i]" = "--"
                    set cmd_start (math $i + 1)
                    break
                end
            end

            if test $cmd_start -eq 0 -o $cmd_start -gt (count $argv)
                echo "Usage: aws-exec -- command [args...]" >&2
                return 1
            end

            # Check if logged in to AWS
            if not aws sts get-caller-identity > /dev/null 2>&1
                echo "Error: AWS not logged in or credentials expired" >&2
                echo "Run 'aws login' to authenticate" >&2
                return 1
            end

            # Get credentials with proper quoting and run command
            set -l env_vars (aws configure export-credentials --format env-no-export | sed 's/=\(.*\)/="\1"/')
            eval $env_vars $argv[$cmd_start..-1]
          '';
        };
      };
    };
  };

  # Also enable fish at system level
  programs.fish = {
    enable = true;
    shellAliases = {
      # Keep in sync with home-manager aliases above
      install-nix = "sudo darwin-rebuild switch --flake ~/.dotfiles/";

      # Single-line: multi-line alias puts appended $argv on own line
      # -> "The expanded command was empty"
      update-nix = "nix flake update --flake ~/.dotfiles && ~/.dotfiles/scripts/update-claude-code.sh && sudo darwin-rebuild switch --flake ~/.dotfiles/";

      update-all = "nix flake update --flake ~/.dotfiles && ~/.dotfiles/scripts/update-claude-code.sh && sudo darwin-rebuild switch --flake ~/.dotfiles/ && duckdb -c 'UPDATE EXTENSIONS;'";

      # Reload fish config
      reload-fish = "source ~/.config/fish/config.fish";

      # Prevent overwriting or deleting by accident
      mv = "mv -iv";
      rm = "rm -iv";
    };
  };

  # FIXME: these don't seem to work for now :(
  environment.systemPackages = with pkgs; [
    fishPlugins.z
    fishPlugins.bang-bang
    # TODO fishPlugins.fzf-fish is not building because of weird issues
    # See more: https://github.com/NixOS/nixpkgs/issues/410069
    #fishPlugins.fzf-fish
    #fzf
    fishPlugins.forgit
    fishPlugins.hydro
    fishPlugins.grc
    grc
  ];
}
