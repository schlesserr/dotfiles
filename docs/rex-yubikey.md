# Rex YubiKey

Encaminhamento temporário de uma identidade SSH protegida por YubiKey do macOS para um servidor remoto através do Rex.

## Requisitos

- macOS com OpenSSH instalado pelo Homebrew.
- Rex com suporte a SSH Agent Forwarding.
- YubiKey com credencial residente ED25519-SK.
- Servidor remoto cadastrado no Rex.
- GNU Stow para instalação do executável.

## Utilização

| Comando | Finalidade |
|---|---|
| `rex-yubikey archlinux` | Utilizar a chave principal |
| `rex-yubikey archlinux --backup` | Utilizar a chave de backup |
| `rex-yubikey archlinux --ttl 2h` | Personalizar a validade da identidade |
| `rex-yubikey --help` | Exibir ajuda |

## Segurança

- Agente SSH isolado e temporário.
- PIN solicitado através de diálogo nativo do macOS.
- Confirmação por toque físico.
- Validade padrão da identidade de uma hora.
- Nenhum armazenamento do PIN.
- Encerramento do agente e limpeza dos arquivos temporários ao sair normalmente ou por sinais tratados.

O TTL controla a validade da identidade, não a duração do encaminhamento.

Enquanto o encaminhamento estiver ativo, processos autorizados a acessar o agente remoto poderão solicitar assinaturas. Utilize somente servidores confiáveis.

## Encerramento

Pressione `Ctrl+C` no terminal em que a ferramenta está sendo executada.

## Validação

- Autenticação GitHub com ambas as YubiKeys.
- Git fetch através do Rex com a chave principal.
- Assinatura remota de commits com a chave principal.
- Verificação criptográfica das assinaturas.
- Encerramento automático do agente.
- Limpeza dos arquivos temporários.

## Limitações

- Execução exclusivamente no macOS.
- Requer a presença física da YubiKey no Mac.
- A conexão inicial do Rex pode solicitar a senha do servidor remoto.
- A limpeza automática não é garantida em caso de SIGKILL.
