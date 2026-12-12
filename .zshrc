# PATH
typeset -U path PATH

path=("$HOME/.local/bin" $path)

if [[ -d "$HOME/.duckdb/cli/latest" ]]; then
    path=("$HOME/.duckdb/cli/latest" $path)
fi

export PATH

# Oh My Zsh
export ZSH="$HOME/.oh-my-zsh"
ZSH_THEME="robbyrussell"

plugins=(
    git
    vi-mode
    colored-man-pages
    zsh-syntax-highlighting
)

VI_MODE_SET_CURSOR=true
MODE_INDICATOR="%F{yellow}+%f"

if [[ -f "$ZSH/oh-my-zsh.sh" ]]; then
    source "$ZSH/oh-my-zsh.sh"
else
    bindkey -v
fi

# Environment
export EDITOR=vim
export BAT_THEME="1337"
export VIMINIT='source ~/.vim/init.vim'
export TERMINAL='xterm-ghostty'

# FZF
if command -v fd >/dev/null 2>&1; then
    export FZF_DEFAULT_COMMAND='fd --type f -H'
    export FZF_CTRL_T_COMMAND="$FZF_DEFAULT_COMMAND"
fi

if command -v fzf >/dev/null 2>&1; then
    if _fzf_init="$(fzf --zsh 2>/dev/null)"; then
        eval "$_fzf_init"
    elif [[ -f "$HOME/.fzf.zsh" ]]; then
        source "$HOME/.fzf.zsh"
    fi
    unset _fzf_init
fi

# Aliases
alias :q='exit'
alias v='vim'
alias sa='source .venv/bin/activate'
alias da='deactivate'

if command -v eza >/dev/null 2>&1; then
    alias ls='eza -l'
    alias la='eza -la'
    alias ezp='eza -la --git -I ".git|.ruff_cache|__pycache__|.venv" -T'
else
    alias la='ls -la'
fi

if [[ "$OSTYPE" == linux* ]]; then
    alias rr='reboot'
fi

# Podman
plog() {
    if command -v bat >/dev/null 2>&1; then
        podman logs "$@" | bat --paging=never -l log
    else
        podman logs "$@"
    fi
}

# Vim command-line editing
autoload -U edit-command-line
zle -N edit-command-line
bindkey -M vicmd v edit-command-line

# Oh My Posh
if command -v oh-my-posh >/dev/null 2>&1 &&
   [[ -f "$HOME/.config/ohmyposh/zen.toml" ]]; then
    eval "$(oh-my-posh init zsh --config "$HOME/.config/ohmyposh/zen.toml")"
fi

# Zoxide
if command -v zoxide >/dev/null 2>&1; then
    eval "$(zoxide init zsh)"
fi

# Dart completion
if [[ -f "$HOME/.dart-cli-completion/zsh-config.zsh" ]]; then
    source "$HOME/.dart-cli-completion/zsh-config.zsh"
fi

# Atuin
if command -v atuin >/dev/null 2>&1; then
    eval "$(atuin init zsh)"
fi

# Cross-platform clipboard
clip() {
    case "$OSTYPE" in
        darwin*)
            pbcopy
            ;;
        linux*)
            if [[ -n "${WAYLAND_DISPLAY:-}" ]] &&
               command -v wl-copy >/dev/null 2>&1; then
                wl-copy
            elif [[ -n "${DISPLAY:-}" ]] &&
                 command -v xclip >/dev/null 2>&1; then
                xclip -selection clipboard
            else
                printf 'Clipboard indisponível.\n' >&2
                return 1
            fi
            ;;
        *)
            printf 'Sistema operacional não suportado.\n' >&2
            return 1
            ;;
    esac
}
