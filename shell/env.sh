# env.sh - pocket-server environment. POSIX, sourced by every shell.

# Put ~/.local/bin (where the pocket-server command is linked) on PATH, once.
case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) PATH="$HOME/.local/bin:$PATH" ;;
esac
export PATH
