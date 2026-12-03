#!/bin/bash
# Gera o certificado HTTPS do Sistema de Bancas para uso na rede local.
#
# Cria uma autoridade certificadora (CA) local e, com ela, o certificado do servidor válido para
# localhost, o nome deste computador (.local) e os IPs atuais da rede. Os navegadores só deixam de
# mostrar "Não seguro" depois que o certificado da CA (.certs/ca.crt) é instalado como confiável em
# cada dispositivo: veja as instruções no final.
#
# Uso:
#   bash gerar-certificado-https.sh            gera (ou renova) o certificado do servidor
#   bash gerar-certificado-https.sh confiar    também marca a CA como confiável neste Mac (pede sudo)
#
# Rode de novo se o IP do computador na rede mudar. A CA é reaproveitada, então os dispositivos que
# já confiam nela continuam funcionando sem reinstalar nada.
set -euo pipefail

cd "$(dirname "$0")"
DIR=.certs
mkdir -p "$DIR"
chmod 700 "$DIR"

command -v openssl >/dev/null || { echo 'openssl não encontrado.' >&2; exit 1; }

# 1. Autoridade certificadora local (10 anos). A chave nunca sai deste computador.
if [ ! -f "$DIR/ca.key" ] || [ ! -f "$DIR/ca.crt" ]; then
  echo '> Criando a autoridade certificadora local'
  openssl genrsa -out "$DIR/ca.key" 2048 2>/dev/null
  openssl req -x509 -new -key "$DIR/ca.key" -sha256 -days 3650 \
    -subj "/CN=Sistema de Bancas - CA local ($(hostname -s))" \
    -addext 'basicConstraints=critical,CA:TRUE' \
    -addext 'keyUsage=critical,keyCertSign,cRLSign' \
    -out "$DIR/ca.crt"
  chmod 600 "$DIR/ca.key"
fi

# 2. Nomes e IPs cobertos pelo certificado do servidor.
SAN="DNS:localhost,IP:127.0.0.1,IP:::1"
HOST_LOCAL="$(scutil --get LocalHostName 2>/dev/null || hostname -s)"
[ -n "$HOST_LOCAL" ] && SAN="$SAN,DNS:$HOST_LOCAL.local,DNS:$HOST_LOCAL"
IPS=""
for ifc in $(ifconfig -l 2>/dev/null); do
  ip="$(ipconfig getifaddr "$ifc" 2>/dev/null || true)"
  [ -n "$ip" ] && [ "$ip" != 127.0.0.1 ] && IPS="$IPS $ip" && SAN="$SAN,IP:$ip"
done

# 3. Certificado do servidor (825 dias: limite aceito pelos dispositivos Apple).
echo '> Gerando o certificado do servidor'
EXT="$(mktemp)"
trap 'rm -f "$EXT" "$DIR/server.csr"' EXIT
cat > "$EXT" <<EOF
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=$SAN
EOF
openssl genrsa -out "$DIR/server.key" 2048 2>/dev/null
chmod 600 "$DIR/server.key"
openssl req -new -key "$DIR/server.key" -subj "/CN=${HOST_LOCAL:-localhost}" -out "$DIR/server.csr"
openssl x509 -req -in "$DIR/server.csr" -CA "$DIR/ca.crt" -CAkey "$DIR/ca.key" -CAcreateserial \
  -days 825 -sha256 -extfile "$EXT" -out "$DIR/server.crt" 2>/dev/null

# 4. Ativa o HTTPS no .env.
[ -f .env ] || cp .env.example .env
set_env() {
  if grep -q "^$1=" .env; then
    sed -i '' "s|^$1=.*|$1=$2|" .env
  else
    printf '%s=%s\n' "$1" "$2" >> .env
  fi
}
set_env HTTPS_CERT "$DIR/server.crt"
set_env HTTPS_KEY "$DIR/server.key"

# 5. Opcional: confiar na CA neste Mac.
if [ "${1:-}" = confiar ]; then
  echo '> Marcando a CA como confiável neste Mac (pode pedir a senha de administrador)'
  sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain "$DIR/ca.crt"
fi

PORT="$(sed -n 's/^PORT=\(.*\)$/\1/p' .env | tail -1)"; PORT="${PORT:-3000}"
echo
echo "Pronto. Certificado válido para: $(echo "$SAN" | sed 's/DNS://g; s/IP://g; s/,/, /g')"
echo "Reinicie o sistema (./start.sh parar && ./start.sh) e acesse:"
echo "  https://localhost:$PORT"
for ip in $IPS; do echo "  https://$ip:$PORT"; done
echo
echo "Para o navegador não mostrar \"Não seguro\", instale o certificado da CA em cada dispositivo:"
echo "  • Este Mac: bash gerar-certificado-https.sh confiar"
echo "  • Outros dispositivos: abra https://<ip>:$PORT/certificado.crt (aceite o aviso só desta vez) e instale:"
echo "      iPhone/iPad: Ajustes > Perfil Baixado > Instalar; depois Ajustes > Geral > Sobre >"
echo "                   Ajustes de Confiança de Certificados > ative a CA \"Sistema de Bancas\"."
echo "      Android:     Configurações > Segurança > Criptografia e credenciais > Instalar certificado > Certificado CA."
echo "      Windows:     abra o arquivo > Instalar certificado > Máquina local >"
echo "                   \"Autoridades de Certificação Raiz Confiáveis\"."
echo "      Mac:         abra o arquivo no Acesso às Chaves > clique duas vezes na CA > Confiar > Sempre confiar."
echo "  (Firefox usa repositório próprio: Configurações > Certificados > Autoridades > Importar.)"
