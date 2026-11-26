# Stack DNS recursiva v2.0

DNS recursivo para ISP com telemetria por consulta, dashboards e interface SQL.

```
Clientes ──► Unbound (:53/:5300) ──dnstap (socket Unix)──► dnstap-collector (Go)
                                                                 │ INSERT em batch
                                                                 ▼
                      Grafana (:3000) ◄── ClickHouse (:8123/:9000) ──► ClickHouse UI (:8080)
                                                │ Prometheus (:9363)
                                                ▼
                                   Zabbix Agent2 ──► Zabbix (:8081 web / :10051)
```

| Componente | Tecnologia | Porta |
|---|---|---|
| DNS recursivo | Unbound 1.22 | 53 / 5300 |
| Coletor dnstap | Go | — |
| Banco | ClickHouse 24.6 | 8123 / 9000 / 9363 |
| Dashboards | Grafana 11.1 | 3000 |
| Interface SQL | Nginx + HTML | 8080 |
| Monitoramento | Zabbix 7.0 LTS + PostgreSQL | 8081 / 10051 |

Requisitos: Ubuntu 22.04, Docker 24+ com Compose v2, 8 vCPU / 13 GB RAM, NVMe.

## Deploy

```bash
cp .env.example .env && nano .env          # CLICKHOUSE_PASSWORD, GRAFANA_ADMIN_PASSWORD
sudo bash clickhouse/host-tuning.sh

cd clickhouse       && docker compose up -d   # aguarde ficar healthy (~60s)
cd ../dnstap-collector && docker compose up -d
cd ../unbound       && docker compose up -d
cd ../grafana       && docker compose up -d
cd ../clickhouse-ui && docker compose up -d
```

> O `dnstap-collector` **precisa subir antes do Unbound**: o Unbound conecta no
> socket ao iniciar e não tenta reconectar.

Antes, ajuste em `unbound/conf/unbound.conf` o `access-control` da sua subnet
de clientes e as `forward-zone` internas.

Verificação:

```bash
dig @127.0.0.1 google.com A +short
docker logs dnstap-collector --tail 10      # deve mostrar "flush OK"
docker exec clickhouse clickhouse-client --user admin --password SUA_SENHA \
  -q "SELECT count() FROM dns_telemetry.dns_queries"
```

| Interface | URL |
|---|---|
| Grafana | `http://IP:3000` (admin / senha do `.env`) |
| ClickHouse UI | `http://IP:8080` |
| ClickHouse Play | `http://IP:8123/play` |
| Métricas Prometheus | `http://IP:9363/metrics` |
| Zabbix Web | `http://IP:8081` |

## Boot automático

`dns-stack.service` (systemd) roda `start-stack.sh`, que sobe em ordem,
esperando `healthy`: **dnstap-collector → Unbound → ClickHouse UI**.

- **ClickHouse e Grafana não sobem no boot**; inicie manualmente quando precisar.
- **Zabbix local nunca sobe no boot**, por design: é o lab da migração, e com
  três instâncias coletando os mesmos equipamentos a carga SNMP sobe 41% e os
  equipamentos dão timeout. Detalhes e comandos sob demanda no próprio `start-stack.sh`.

```bash
sudo cp dns-stack.service /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable dns-stack.service
journalctl -u dns-stack.service -n 50 --no-pager
```

Os containers têm `restart: unless-stopped`; o serviço só cuida da **ordem** no boot.

## Zabbix

`zabbix/` traz PostgreSQL + Server + Web + Agent2. O Agent2 roda em
`network_mode: host` para alcançar `unbound-control` (127.0.0.1:8953) e o
socket Docker. Chaves: `dns.unbound.stat[<chave>]` (mesmas do
`unbound-control stats_noreset`), `dns.clickhouse.stat[<métrica>]` (endpoint
`:9363`) e `docker.*` com LLD de containers. Host, itens, triggers e dashboard
são criados via API JSON-RPC.

## ClickHouse

| Tabela | Conteúdo | Retenção |
|---|---|---|
| `dns_queries` | Consultas brutas | 30 dias |
| `dns_queries_1min` | Agregado por minuto | 90 dias |
| `top_domains` / `top_clients` | Rankings por hora | 30 dias |
| `nxdomain_tracker` | NXDOMAIN por cliente | 15 dias |
| `tld_distribution` | Distribuição por TLD | 30 dias |
| `v_stats_last_hour` | Resumo da última hora (view) | — |

Schema e materialized views em `clickhouse/initdb/01_schema.sql`; dashboard em
`grafana/dashboards/dns-overview.json`.

```sql
-- Clientes com mais NXDOMAIN na última hora (bots/malware)
SELECT client_ip, countIf(rcode='NXDOMAIN') AS nxdomain, count() AS total
FROM dns_telemetry.dns_queries
WHERE ts >= now() - INTERVAL 1 HOUR
GROUP BY client_ip ORDER BY nxdomain DESC LIMIT 20;
```

## Variáveis de ambiente

| Variável | Padrão | Descrição |
|---|---|---|
| `CLICKHOUSE_PASSWORD` | — | Senha do admin do ClickHouse |
| `GRAFANA_ADMIN_PASSWORD` | — | Senha do admin do Grafana |
| `SERVER_ID` | `dns-01` | Identificador do servidor nos dashboards |
| `BATCH_SIZE` | `500` | Linhas por INSERT |
| `FLUSH_INTERVAL_MS` | `1000` | Intervalo máximo de flush |
| `DNSTAP_SOCKET` | `/var/dnstap/dnstap.sock` | Socket Unix do dnstap |

## Licença

[MIT](LICENSE): use, modifique e redistribua à vontade, mantendo o aviso de copyright.
