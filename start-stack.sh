#!/usr/bin/env bash
# ============================================================
# start-stack.sh - Sobe a stack completa (DNS + monitoramento) na
# ordem correta. Usado pelo systemd (dns-stack.service) no boot, mas
# pode ser rodado manualmente a qualquer momento (idempotente: "docker
# compose up -d" nao recria containers ja rodando e saudaveis).
#
# Ordem critica:
#   1. dnstap-collector - precisa criar o socket ANTES do Unbound subir
#   2. Unbound           - conecta no socket dnstap ao iniciar (nao retenta)
# ============================================================
set -euo pipefail

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_PREFIX="[start-stack]"

log() {
    echo "${LOG_PREFIX} $(date '+%Y-%m-%d %H:%M:%S') - $*"
}

wait_healthy() {
    local container="$1"
    local timeout="${2:-90}"
    local elapsed=0
    log "aguardando '${container}' ficar healthy (timeout ${timeout}s)..."
    while [[ $elapsed -lt $timeout ]]; do
        status=$(docker inspect --format='{{.State.Health.Status}}' "$container" 2>/dev/null || echo "missing")
        if [[ "$status" == "healthy" ]]; then
            log "'${container}' healthy"
            return 0
        fi
        sleep 3
        elapsed=$((elapsed + 3))
    done
    log "aviso: '${container}' nao ficou healthy em ${timeout}s (status=${status}), seguindo mesmo assim"
    return 0
}

up() {
    local dir="$1"
    shift
    log "subindo stack em ${dir}${*:+ (servicos: $*)}..."
    (cd "${BASE_DIR}/${dir}" && docker compose up -d "$@")
}

# 1. Coletor dnstap (cria o socket antes do Unbound)
up dnstap-collector
wait_healthy dnstap-collector 30

# 2. Unbound (conecta no socket dnstap ao iniciar)
up unbound
wait_healthy unbound 60

# Grafana e ClickHouse ficam parados no boot; inicie-os manualmente quando precisar.
up clickhouse-ui

# Zabbix local: NAO sobe no boot, nenhum servico.
#
# A stack de zabbix/ e o lab da migracao para o o Zabbix de producao, usado sob
# demanda. Fica inteiramente parada por padrao:
#
#   - 'zabbix-server' (coletor): com as tres instancias coletando os mesmos
#     equipamentos a carga SNMP sobe +41% e os equipamentos dao timeout. Um timeout
#     durante a validacao e indistinguivel de "a migracao quebrou".
#   - 'zabbix-web' / 'zabbix-agent' / 'zabbix-postgres': nada os consome.
#     Nenhum datasource do Grafana aponta para :8081, e o host 'dns-01'
#     do agent nao existe nem na origem nem no destino.
#
# Todos os servicos estao com 'restart: "no"' no compose. As duas coisas sao
# necessarias: so a politica de restart nao basta, porque um
# 'docker compose up -d' aqui religava tudo a cada boot.
#
# Para subir sob demanda (ver zabbix/lab/foco-lab.py):
#   cd zabbix && docker compose up -d zabbix-postgres zabbix-web
#   cd zabbix && docker compose start zabbix-server   # so se for coletar

log "stack completa iniciada (zabbix local nao incluido, por design)"
