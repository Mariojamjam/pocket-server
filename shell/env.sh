# env.sh - pocket-server environment. POSIX, sourced by every shell.

# Put user-local scripts (bin/ commands) on PATH, once.
case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) PATH="$HOME/.local/bin:$PATH" ;;
esac
export PATH
