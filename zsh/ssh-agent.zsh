#!/usr/bin/env zsh

() {
  emulate -L zsh

  command -v ssh-agent >/dev/null 2>&1 || return 0

  local short_hostname="${HOST%%.*}"
  local agent_env_file="${HOME}/.ssh/agent.${short_hostname}.${USER}"
  local agent_status
  local key_file

  ssh-add -l >/dev/null 2>&1
  agent_status=$?

  if (( agent_status == 2 )) && [[ -f "${agent_env_file}" ]]; then
    source "${agent_env_file}" >/dev/null
    ssh-add -l >/dev/null 2>&1
    agent_status=$?
  fi

  if (( agent_status == 2 )); then
    (
      umask 077
      mkdir -p "${HOME}/.ssh" && ssh-agent -s >| "${agent_env_file}"
    ) && source "${agent_env_file}" >/dev/null
    ssh-add -l >/dev/null 2>&1
    agent_status=$?
  fi

  if (( agent_status == 1 )) && [[ -d "${HOME}/.ssh/keys" ]]; then
    for key_file in "${HOME}/.ssh/keys/"*(N-.); do
      [[ "${key_file}" == *.pub ]] && continue
      ssh-add "${key_file}"
    done
  fi
}
