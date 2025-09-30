#!/bin/bash
#############################################################
# Script de Setup Completo da Infraestrutura SSL/C2
# Autor: Quantum Team
# Versão: 2.0
# Data: 2024
#############################################################

set -e  # Parar em caso de erro

# Cores para output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Configurações (EDITAR ANTES DE EXECUTAR)
DOMAIN="promosepotify.com"
EMAIL="admin@promosepotify.com"
SSH_PORT="2222"
QUANTUM_USER="quantum"
QUANTUM_PASS="QuantumSecure2024!"
BACKUP_VPS="backup.promosepotify.com"

# Função de log
log() {
    echo -e "${GREEN}[$(date '+%Y-%m-%d %H:%M:%S')]${NC} $1"
}

error() {
    echo -e "${RED}[ERROR]${NC} $1"
    exit 1
}

warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

#############################################################
# FASE 1: VERIFICAÇÕES INICIAIS
#############################################################

check_root() {
    if [[ $EUID -ne 0 ]]; then
        error "Este script deve ser executado como root!"
    fi
}

check_os() {
    if [[ ! -f /etc/os-release ]]; then
        error "Sistema operacional não suportado!"
    fi
    
    . /etc/os-release
    if [[ "$ID" != "ubuntu" ]] && [[ "$ID" != "debian" ]]; then
        error "Este script suporta apenas Ubuntu/Debian!"
    fi
    
    log "Sistema detectado: $PRETTY_NAME"
}

#############################################################
# FASE 2: ATUALIZAÇÃO DO SISTEMA
#############################################################

update_system() {
    log "Atualizando sistema..."
    apt update && apt upgrade -y
    apt install -y curl wget git vim htop ncdu tmux net-tools software-properties-common
    log "Sistema atualizado com sucesso!"
}

#############################################################
# FASE 3: CRIAÇÃO DE USUÁRIO
#############################################################

create_user() {
    log "Criando usuário $QUANTUM_USER..."
    
    if id "$QUANTUM_USER" &>/dev/null; then
        warning "Usuário $QUANTUM_USER já existe"
    else
        useradd -m -s /bin/bash "$QUANTUM_USER"
        echo "$QUANTUM_USER:$QUANTUM_PASS" | chpasswd
        usermod -aG sudo "$QUANTUM_USER"
        log "Usuário $QUANTUM_USER criado com sucesso!"
    fi
    
    # Configurar sudoers sem senha
    echo "$QUANTUM_USER ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/$QUANTUM_USER
}

#############################################################
# FASE 4: HARDENING SSH
#############################################################

secure_ssh() {
    log "Configurando segurança SSH..."
    
    # Backup da configuração original
    cp /etc/ssh/sshd_config /etc/ssh/sshd_config.backup
    
    # Configurações de segurança
    cat > /etc/ssh/sshd_config << EOF
Port $SSH_PORT
Protocol 2
HostKey /etc/ssh/ssh_host_rsa_key
HostKey /etc/ssh/ssh_host_ecdsa_key
HostKey /etc/ssh/ssh_host_ed25519_key

# Logging
SyslogFacility AUTH
LogLevel INFO

# Authentication
LoginGraceTime 60
PermitRootLogin no
StrictModes yes
MaxAuthTries 3
MaxSessions 10

PubkeyAuthentication yes
PasswordAuthentication yes
PermitEmptyPasswords no
ChallengeResponseAuthentication no

# Security
X11Forwarding no
PrintMotd no
PrintLastLog yes
TCPKeepAlive yes
Compression delayed
ClientAliveInterval 300
ClientAliveCountMax 2
UsePAM yes

# Restrict users
AllowUsers $QUANTUM_USER
EOF
    
    # Reiniciar SSH
    systemctl restart sshd
    log "SSH configurado na porta $SSH_PORT"
}

#############################################################
# FASE 5: CONFIGURAÇÃO DO FIREWALL
#############################################################

setup_firewall() {
    log "Configurando firewall UFW..."
    
    # Instalar UFW se não estiver instalado
    apt install -y ufw
    
    # Configurações padrão
    ufw default deny incoming
    ufw default allow outgoing
    
    # Regras específicas
    ufw allow $SSH_PORT/tcp comment 'SSH'
    ufw allow 80/tcp comment 'HTTP'
    ufw allow 443/tcp comment 'HTTPS'
    ufw allow 8080/tcp comment 'Backend'
    ufw allow 3000/tcp comment 'Grafana'
    
    # Ativar firewall
    echo "y" | ufw enable
    
    log "Firewall configurado e ativo!"
    ufw status verbose
}

#############################################################
# FASE 6: INSTALAÇÃO DO NGINX
#############################################################

install_nginx() {
    log "Instalando Nginx..."
    
    apt install -y nginx
    systemctl enable nginx
    
    # Remover configuração padrão
    rm -f /etc/nginx/sites-enabled/default
    
    # Criar diretório para o site
    mkdir -p /var/www/quantum
    chown -R www-data:www-data /var/www/quantum
    
    log "Nginx instalado com sucesso!"
}

#############################################################
# FASE 7: INSTALAÇÃO DO CERTBOT (LET'S ENCRYPT)
#############################################################

install_certbot() {
    log "Instalando Certbot..."
    
    apt install -y certbot python3-certbot-nginx
    
    # Criar certificado
    log "Gerando certificado SSL para $DOMAIN..."
    certbot certonly --nginx \
        -d "$DOMAIN" \
        -d "www.$DOMAIN" \
        --non-interactive \
        --agree-tos \
        -m "$EMAIL" || warning "Falha ao gerar certificado. Usando auto-assinado..."
    
    # Se falhar, criar auto-assinado
    if [ ! -f "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" ]; then
        mkdir -p /opt/quantum/certs
        openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
            -keyout /opt/quantum/certs/server.key \
            -out /opt/quantum/certs/server.crt \
            -subj "/C=US/ST=State/L=City/O=Organization/CN=$DOMAIN"
        log "Certificado auto-assinado criado!"
    fi
    
    # Configurar renovação automática
    echo "0 0,12 * * * root certbot renew --quiet" > /etc/cron.d/certbot
}

#############################################################
# FASE 8: CONFIGURAÇÃO DO NGINX COM SSL
#############################################################

configure_nginx_ssl() {
    log "Configurando Nginx com SSL..."
    
    # Determinar caminho do certificado
    if [ -f "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" ]; then
        CERT_PATH="/etc/letsencrypt/live/$DOMAIN/fullchain.pem"
        KEY_PATH="/etc/letsencrypt/live/$DOMAIN/privkey.pem"
    else
        CERT_PATH="/opt/quantum/certs/server.crt"
        KEY_PATH="/opt/quantum/certs/server.key"
    fi
    
    # Gerar DH params se não existir
    if [ ! -f /etc/nginx/dhparam.pem ]; then
        log "Gerando DH parameters (isso pode demorar)..."
        openssl dhparam -out /etc/nginx/dhparam.pem 2048
    fi
    
    # Configuração do site
    cat > /etc/nginx/sites-available/quantum << EOF
# Upstream para o backend
upstream quantum_backend {
    least_conn;
    server 127.0.0.1:8080 max_fails=3 fail_timeout=30s;
    keepalive 32;
}

# Redirect HTTP para HTTPS
server {
    listen 80;
    listen [::]:80;
    server_name $DOMAIN www.$DOMAIN;
    return 301 https://\$server_name\$request_uri;
}

# Configuração HTTPS
server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name $DOMAIN www.$DOMAIN;

    # SSL Configuration
    ssl_certificate $CERT_PATH;
    ssl_certificate_key $KEY_PATH;
    ssl_dhparam /etc/nginx/dhparam.pem;
    
    # Protocolos e Ciphers modernos
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-AES256-GCM-SHA384;
    ssl_prefer_server_ciphers off;
    
    # SSL Session
    ssl_session_timeout 1d;
    ssl_session_cache shared:SSL:50m;
    ssl_session_tickets off;
    
    # OCSP Stapling
    ssl_stapling on;
    ssl_stapling_verify on;
    resolver 8.8.8.8 8.8.4.4 valid=300s;
    resolver_timeout 5s;
    
    # Security Headers
    add_header Strict-Transport-Security "max-age=63072000; includeSubDomains; preload" always;
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header X-XSS-Protection "1; mode=block" always;
    add_header Referrer-Policy "no-referrer-when-downgrade" always;
    
    # Logs
    access_log /var/log/nginx/quantum_access.log;
    error_log /var/log/nginx/quantum_error.log;
    
    # WebSocket endpoint
    location /ws {
        proxy_pass http://quantum_backend;
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        
        # Timeouts para WebSocket
        proxy_connect_timeout 7d;
        proxy_send_timeout 7d;
        proxy_read_timeout 7d;
    }
    
    # API endpoints
    location /api/ {
        proxy_pass http://quantum_backend/;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        
        # Timeouts
        proxy_connect_timeout 60s;
        proxy_send_timeout 60s;
        proxy_read_timeout 60s;
    }
    
    # Health check
    location /health {
        access_log off;
        return 200 '{"status":"ok","server":"quantum","timestamp":"\$date_gmt"}';
        add_header Content-Type application/json;
    }
    
    # Static files (camuflagem)
    location / {
        root /var/www/quantum;
        index index.html index.htm;
        try_files \$uri \$uri/ =404;
    }
    
    # Deny access to hidden files
    location ~ /\. {
        deny all;
        access_log off;
        log_not_found off;
    }
}
EOF
    
    # Ativar site
    ln -sf /etc/nginx/sites-available/quantum /etc/nginx/sites-enabled/
    
    # Testar configuração
    nginx -t || error "Configuração do Nginx inválida!"
    
    # Recarregar Nginx
    systemctl reload nginx
    log "Nginx configurado com SSL!"
}

#############################################################
# FASE 9: INSTALAÇÃO DO FAIL2BAN
#############################################################

install_fail2ban() {
    log "Instalando Fail2ban..."
    
    apt install -y fail2ban
    
    # Configuração para SSH
    cat > /etc/fail2ban/jail.local << EOF
[DEFAULT]
bantime = 3600
findtime = 600
maxretry = 5

[sshd]
enabled = true
port = $SSH_PORT
filter = sshd
logpath = /var/log/auth.log
maxretry = 3

[nginx-http-auth]
enabled = true
filter = nginx-http-auth
port = http,https
logpath = /var/log/nginx/error.log

[nginx-noscript]
enabled = true
port = http,https
filter = nginx-noscript
logpath = /var/log/nginx/access.log
maxretry = 6

[nginx-badbots]
enabled = true
port = http,https
filter = nginx-badbots
logpath = /var/log/nginx/access.log
maxretry = 2

[nginx-noproxy]
enabled = true
port = http,https
filter = nginx-noproxy
logpath = /var/log/nginx/error.log
maxretry = 2
EOF
    
    # Reiniciar Fail2ban
    systemctl restart fail2ban
    systemctl enable fail2ban
    
    log "Fail2ban configurado!"
}

#############################################################
# FASE 10: INSTALAÇÃO DO DOCKER
#############################################################

install_docker() {
    log "Instalando Docker..."
    
    # Remover versões antigas
    apt remove -y docker docker-engine docker.io containerd runc 2>/dev/null || true
    
    # Instalar dependências
    apt install -y \
        apt-transport-https \
        ca-certificates \
        curl \
        gnupg \
        lsb-release
    
    # Adicionar chave GPG do Docker
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /usr/share/keyrings/docker-archive-keyring.gpg
    
    # Adicionar repositório
    echo \
        "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/docker-archive-keyring.gpg] https://download.docker.com/linux/ubuntu \
        $(lsb_release -cs) stable" | tee /etc/apt/sources.list.d/docker.list > /dev/null
    
    # Instalar Docker
    apt update
    apt install -y docker-ce docker-ce-cli containerd.io docker-compose
    
    # Adicionar usuário ao grupo docker
    usermod -aG docker $QUANTUM_USER
    
    # Ativar Docker
    systemctl enable docker
    systemctl start docker
    
    log "Docker instalado com sucesso!"
}

#############################################################
# FASE 11: CONFIGURAÇÃO DO MONITORAMENTO
#############################################################

setup_monitoring() {
    log "Configurando stack de monitoramento..."
    
    # Criar diretório
    mkdir -p /opt/quantum/monitoring
    cd /opt/quantum/monitoring
    
    # Docker Compose para monitoramento
    cat > docker-compose.yml << 'EOF'
version: '3.8'

services:
  prometheus:
    image: prom/prometheus:latest
    container_name: prometheus
    volumes:
      - ./prometheus.yml:/etc/prometheus/prometheus.yml
      - prometheus_data:/prometheus
    command:
      - '--config.file=/etc/prometheus/prometheus.yml'
      - '--storage.tsdb.path=/prometheus'
      - '--web.console.libraries=/etc/prometheus/console_libraries'
      - '--web.console.templates=/etc/prometheus/consoles'
      - '--web.enable-lifecycle'
    ports:
      - "9090:9090"
    restart: unless-stopped

  grafana:
    image: grafana/grafana:latest
    container_name: grafana
    environment:
      - GF_SECURITY_ADMIN_USER=admin
      - GF_SECURITY_ADMIN_PASSWORD=quantum2024
      - GF_INSTALL_PLUGINS=redis-datasource,grafana-piechart-panel
    volumes:
      - grafana_data:/var/lib/grafana
      - ./grafana/provisioning:/etc/grafana/provisioning
    ports:
      - "3000:3000"
    restart: unless-stopped

  node_exporter:
    image: prom/node-exporter:latest
    container_name: node_exporter
    volumes:
      - /proc:/host/proc:ro
      - /sys:/host/sys:ro
      - /:/rootfs:ro
    command:
      - '--path.procfs=/host/proc'
      - '--path.rootfs=/rootfs'
      - '--path.sysfs=/host/sys'
      - '--collector.filesystem.mount-points-exclude=^/(sys|proc|dev|host|etc)($$|/)'
    ports:
      - "9100:9100"
    restart: unless-stopped

  cadvisor:
    image: gcr.io/cadvisor/cadvisor:latest
    container_name: cadvisor
    volumes:
      - /:/rootfs:ro
      - /var/run:/var/run:ro
      - /sys:/sys:ro
      - /var/lib/docker/:/var/lib/docker:ro
      - /dev/disk/:/dev/disk:ro
    ports:
      - "8080:8080"
    restart: unless-stopped

volumes:
  prometheus_data:
  grafana_data:
EOF
    
    # Configuração do Prometheus
    cat > prometheus.yml << 'EOF'
global:
  scrape_interval: 15s
  evaluation_interval: 15s

alerting:
  alertmanagers:
    - static_configs:
        - targets: []

rule_files:
  # - "alerts.yml"

scrape_configs:
  - job_name: 'prometheus'
    static_configs:
      - targets: ['localhost:9090']

  - job_name: 'node'
    static_configs:
      - targets: ['node_exporter:9100']

  - job_name: 'cadvisor'
    static_configs:
      - targets: ['cadvisor:8080']

  - job_name: 'quantum'
    static_configs:
      - targets: ['host.docker.internal:8081']
EOF
    
    # Iniciar monitoramento
    docker-compose up -d
    
    log "Stack de monitoramento configurada!"
    info "Grafana disponível em: http://$DOMAIN:3000"
    info "Login: admin / quantum2024"
}

#############################################################
# FASE 12: CRIAÇÃO DA ESTRUTURA DE DIRETÓRIOS
#############################################################

create_directory_structure() {
    log "Criando estrutura de diretórios..."
    
    mkdir -p /opt/quantum/{server,client,certs,logs,backup,scripts,data}
    mkdir -p /var/log/quantum
    
    # Permissões
    chown -R $QUANTUM_USER:$QUANTUM_USER /opt/quantum
    chmod -R 750 /opt/quantum
    
    log "Estrutura de diretórios criada!"
}

#############################################################
# FASE 13: CONFIGURAÇÃO DE BACKUP AUTOMÁTICO
#############################################################

setup_backup() {
    log "Configurando backup automático..."
    
    # Script de backup
    cat > /opt/quantum/scripts/backup.sh << 'EOF'
#!/bin/bash

# Configurações
BACKUP_DIR="/opt/quantum/backup"
DATE=$(date +%Y%m%d_%H%M%S)
BACKUP_FILE="quantum_backup_$DATE.tar.gz"
RETENTION_DAYS=7

# Criar backup
tar -czf "$BACKUP_DIR/$BACKUP_FILE" \
    /opt/quantum/server \
    /opt/quantum/client \
    /opt/quantum/certs \
    /opt/quantum/data \
    /etc/nginx/sites-available/quantum \
    2>/dev/null

# Remover backups antigos
find "$BACKUP_DIR" -name "quantum_backup_*.tar.gz" -mtime +$RETENTION_DAYS -delete

# Log
echo "[$(date '+%Y-%m-%d %H:%M:%S')] Backup criado: $BACKUP_FILE" >> /var/log/quantum/backup.log

# Enviar para servidor remoto (opcional)
# rsync -avz "$BACKUP_DIR/$BACKUP_FILE" user@backup-server:/path/to/backup/
EOF
    
    chmod +x /opt/quantum/scripts/backup.sh
    
    # Adicionar ao cron (backup diário às 3h)
    echo "0 3 * * * $QUANTUM_USER /opt/quantum/scripts/backup.sh" > /etc/cron.d/quantum-backup
    
    log "Backup automático configurado!"
}

#############################################################
# FASE 14: PÁGINA DE CAMUFLAGEM
#############################################################

create_camouflage_page() {
    log "Criando página de camuflagem..."
    
    cat > /var/www/quantum/index.html << 'EOF'
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>Analytics Platform - Professional Data Analysis</title>
    <style>
        * {
            margin: 0;
            padding: 0;
            box-sizing: border-box;
        }
        
        body {
            font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Oxygen, Ubuntu, sans-serif;
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            min-height: 100vh;
            display: flex;
            justify-content: center;
            align-items: center;
        }
        
        .container {
            background: white;
            border-radius: 20px;
            padding: 60px;
            box-shadow: 0 20px 60px rgba(0,0,0,0.3);
            max-width: 600px;
            text-align: center;
        }
        
        h1 {
            color: #333;
            margin-bottom: 20px;
            font-size: 2.5em;
        }
        
        .logo {
            width: 100px;
            height: 100px;
            margin: 0 auto 30px;
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            border-radius: 50%;
            display: flex;
            align-items: center;
            justify-content: center;
            font-size: 3em;
            color: white;
        }
        
        p {
            color: #666;
            line-height: 1.6;
            margin-bottom: 20px;
        }
        
        .features {
            display: grid;
            grid-template-columns: repeat(2, 1fr);
            gap: 20px;
            margin: 40px 0;
        }
        
        .feature {
            padding: 20px;
            background: #f8f9fa;
            border-radius: 10px;
        }
        
        .feature h3 {
            color: #667eea;
            margin-bottom: 10px;
        }
        
        .cta {
            background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
            color: white;
            padding: 15px 40px;
            border-radius: 50px;
            text-decoration: none;
            display: inline-block;
            margin-top: 20px;
            transition: transform 0.3s;
        }
        
        .cta:hover {
            transform: translateY(-2px);
        }
        
        footer {
            margin-top: 40px;
            padding-top: 20px;
            border-top: 1px solid #eee;
            color: #999;
            font-size: 0.9em;
        }
    </style>
</head>
<body>
    <div class="container">
        <div class="logo">📊</div>
        <h1>Analytics Platform</h1>
        <p>Professional data analysis and business intelligence solutions for modern enterprises.</p>
        
        <div class="features">
            <div class="feature">
                <h3>Real-time Analytics</h3>
                <p>Monitor your data in real-time with advanced visualization tools.</p>
            </div>
            <div class="feature">
                <h3>Custom Reports</h3>
                <p>Generate detailed reports tailored to your business needs.</p>
            </div>
            <div class="feature">
                <h3>Data Security</h3>
                <p>Enterprise-grade security with end-to-end encryption.</p>
            </div>
            <div class="feature">
                <h3>API Integration</h3>
                <p>Seamless integration with your existing tools and workflows.</p>
            </div>
        </div>
        
        <p><strong>API Access:</strong> For API documentation and access credentials, please contact your system administrator.</p>
        
        <a href="#" class="cta">Request Access</a>
        
        <footer>
            <p>&copy; 2024 Analytics Platform. All rights reserved.</p>
            <p>Version 2.0.1 | Status: Operational</p>
        </footer>
    </div>
</body>
</html>
EOF
    
    # Criar robots.txt para evitar indexação
    cat > /var/www/quantum/robots.txt << 'EOF'
User-agent: *
Disallow: /
EOF
    
    log "Página de camuflagem criada!"
}

#############################################################
# FASE 15: SCRIPT DE MONITORAMENTO
#############################################################

create_monitoring_script() {
    log "Criando script de monitoramento..."
    
    cat > /opt/quantum/scripts/monitor.sh << 'EOF'
#!/bin/bash

# Cores
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

clear
echo "========================================="
echo "     QUANTUM C2 - MONITOR DE STATUS      "
echo "========================================="
echo ""

# Verificar Nginx
if systemctl is-active --quiet nginx; then
    echo -e "Nginx:        ${GREEN}[ONLINE]${NC}"
else
    echo -e "Nginx:        ${RED}[OFFLINE]${NC}"
fi

# Verificar Docker
if systemctl is-active --quiet docker; then
    echo -e "Docker:       ${GREEN}[ONLINE]${NC}"
else
    echo -e "Docker:       ${RED}[OFFLINE]${NC}"
fi

# Verificar Fail2ban
if systemctl is-active --quiet fail2ban; then
    echo -e "Fail2ban:     ${GREEN}[ONLINE]${NC}"
else
    echo -e "Fail2ban:     ${RED}[OFFLINE]${NC}"
fi

echo ""
echo "========================================="
echo "            CONTAINERS DOCKER            "
echo "========================================="
docker ps --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}"

echo ""
echo "========================================="
echo "              USO DE RECURSOS            "
echo "========================================="
echo "CPU: $(top -bn1 | grep "Cpu(s)" | awk '{print $2}' | cut -d'%' -f1)%"
echo "RAM: $(free -h | awk '/^Mem:/ {print $3 "/" $2}')"
echo "Disk: $(df -h / | awk 'NR==2 {print $3 "/" $2 " (" $5 ")"}')"

echo ""
echo "========================================="
echo "            CONEXÕES ATIVAS              "
echo "========================================="
netstat -tn | grep :443 | grep ESTABLISHED | wc -l | xargs echo "HTTPS (443):"
netstat -tn | grep :8080 | grep ESTABLISHED | wc -l | xargs echo "Backend (8080):"

echo ""
echo "========================================="
echo "             ÚLTIMOS LOGS                "
echo "========================================="
echo "Nginx Access (últimas 5 linhas):"
tail -5 /var/log/nginx/quantum_access.log 2>/dev/null || echo "Sem logs"

echo ""
echo "========================================="
echo "            IPs BLOQUEADOS               "
echo "========================================="
fail2ban-client status sshd 2>/dev/null | grep "Banned IP" || echo "Nenhum IP bloqueado"

echo ""
echo "========================================="
echo "Atualizado em: $(date '+%Y-%m-%d %H:%M:%S')"
EOF
    
    chmod +x /opt/quantum/scripts/monitor.sh
    
    log "Script de monitoramento criado!"
}

#############################################################
# FASE 16: CONFIGURAÇÕES FINAIS
#############################################################

final_setup() {
    log "Aplicando configurações finais..."
    
    # Otimizações do kernel
    cat >> /etc/sysctl.conf << 'EOF'

# Quantum C2 Optimizations
net.core.somaxconn = 65535
net.ipv4.tcp_max_syn_backlog = 8192
net.ipv4.tcp_syncookies = 1
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_fin_timeout = 30
net.ipv4.ip_local_port_range = 10000 65000
net.core.netdev_max_backlog = 8192
fs.file-max = 2097152
EOF
    
    sysctl -p
    
    # Limites do sistema
    cat >> /etc/security/limits.conf << 'EOF'
* soft nofile 65535
* hard nofile 65535
* soft nproc 32768
* hard nproc 32768
EOF
    
    # Criar serviço systemd para Quantum
    cat > /etc/systemd/system/quantum-c2.service << 'EOF'
[Unit]
Description=Quantum C2 Server
After=network.target

[Service]
Type=simple
User=quantum
WorkingDirectory=/opt/quantum/server
ExecStart=/opt/quantum/server/quantum-server
Restart=
