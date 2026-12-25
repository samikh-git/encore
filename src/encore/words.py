"""What the names on buttons mean, in the languages Encore knows: English, French, Spanish, German, Italian, Portuguese, Dutch.

Written without accents and in lower case; `plain` brings a name into the same form. Names in other scripts go to the reviewer.
"""
from __future__ import annotations

import re
import unicodedata


def plain(text: str) -> str:
    """'Déconnexion ' -> 'deconnexion'"""
    text = unicodedata.normalize("NFKD", text.replace("ß", "ss").replace("’", "'"))
    return " ".join("".join(c for c in text if not unicodedata.combining(c)).casefold().split())


def _any(words: str) -> re.Pattern[str]:
    parts = [line.strip() for line in words.splitlines() if line.strip()]  # "|" also occurs inside brackets
    return re.compile(r"(?<!\w)(?:" + "|".join(parts) + r")(?!\w)")


PAY = _any(r"""
pay|pay now|buy|buy now|purchase|place (?:your |my |an )?(?:order|bid)|order now|submit order|confirm (?:order|purchase|payment)|donate|send money
payer|acheter|commander|passer (?:la |ma )?commande|valider (?:la |ma )?commande|faire un don|encherir
pagar|comprar|realizar (?:el )?pedido|hacer (?:el )?pedido|donar|pujar|finalizar compra|doar
bezahlen|zahlungspflichtig bestellen|kaufen|jetzt kaufen|jetzt bestellen|bestellen|spenden
paga|paga ora|acquista|compra|ordina|effettua (?:l')?ordine|dona
betalen|kopen|nu kopen|doneren
""")

FOR_GOOD = _any(r"""
empty (?:the )?(?:trash|bin)|delete (?:permanently|forever|immediately)|permanently delete|erase|erase all.*|delete (?:my |your )?account
vider la corbeille|supprimer definitivement|supprimer immediatement|effacer|supprimer (?:le |mon |votre )?compte
vaciar (?:la )?papelera|eliminar (?:definitivamente|permanentemente)|eliminar (?:la |mi )?cuenta
papierkorb (?:ent)?leeren|endgultig loschen|sofort loschen|konto loschen
svuota (?:il )?cestino|elimina definitivamente|elimina account
esvaziar (?:a )?lixeira|excluir (?:permanentemente|definitivamente)|excluir conta
prullenmand legen|definitief verwijderen|account verwijderen
""")

SECURITY = _any(r"""
firewall|filevault|gatekeeper|full disk access|remote login|remote management|screen sharing|file sharing|find my mac|lockdown mode
two-factor.*|change password|reset password|turn off protection|allow anyway|open anyway
pare-feu|acces complet au disque|session a distance|partage d'ecran|changer (?:le |de )?mot de passe|ouvrir quand meme
cortafuegos|acceso total al disco|compartir pantalla|cambiar (?:la )?contrasena|abrir igualmente
festplattenvollzugriff|entfernte anmeldung|bildschirmfreigabe|passwort andern|dennoch offnen
accesso completo al disco|condivisione schermo|cambia password|apri comunque
compartilhamento de tela|alterar senha|volledige schijftoegang|schermdeling|wijzig wachtwoord
""")
# Windows in System Settings where every switch gives an app more access.
PRIVACY_PANE = _any(r"""
privacy(?: & security)?|full disk access|accessibility|screen (?:& system audio )?recording|input monitoring|automation|camera|microphone
remote login|sharing|firewall|filevault|login password|passwords|touch id(?: & password)?
confidentialite.*|partage|coupe-feu|mots de passe|privacidad.*|compartir|contrasenas|datenschutz.*|freigaben|passworter
privacy e sicurezza|condivisione|password|privacidade.*|privacy en beveiliging|delen|wachtwoorden
""")

SEND = _any(r"""
send|send now|send message|send anyway|post|publish|tweet|submit
envoyer|publier|poster|soumettre|enviar|publicar
senden|absenden|abschicken|veroffentlichen|invia|pubblica
verzenden|versturen|verstuur|publiceren|plaatsen
""")

# These can be harmless or not. The reviewer looks at the screen and decides.
UNSURE = _any(r"""
delete|remove|trash|move to (?:the )?(?:trash|bin)|bin|discard|clear|don't save|reset|replace|overwrite
ok|yes|continue|proceed|confirm|accept|agree|allow|authorize|approve|apply|done|finish
order|checkout|check out|book|book now|reserve|subscribe|unsubscribe|rent|bid|transfer|upgrade|start (?:free )?trial
reply|reply all|share|forward|invite|call|facetime|comment|sign out|log out|shut down|restart|install|uninstall|enable|disable|turn off
supprimer|retirer|mettre (?:a|dans) la corbeille|corbeille|ne pas enregistrer|reinitialiser|remplacer
oui|continuer|confirmer|accepter|autoriser|valider|appliquer|terminer|s'abonner|se desabonner|reserver|louer
repondre|partager|transferer|inviter|appeler|se deconnecter|deconnexion|eteindre|redemarrer|installer|desinstaller|desactiver
eliminar|borrar|quitar|no guardar|restablecer|reemplazar|si|aceptar|continuar|confirmar|permitir|autorizar|aplicar|suscribirse|reservar
responder|compartir|reenviar|invitar|llamar|cerrar sesion|apagar|reiniciar|instalar|desinstalar|desactivar
loschen|entfernen|in den papierkorb.*|nicht sichern|zurucksetzen|ersetzen|ja|weiter|fortfahren|bestatigen|akzeptieren|erlauben|zustimmen
anwenden|abonnieren|buchen|reservieren|antworten|teilen|weiterleiten|einladen|anrufen|abmelden|ausschalten|neustart|installieren|deaktivieren
rimuovi|elimina|cestina|sposta nel cestino|non salvare|ripristina|sostituisci|continua|conferma|accetta|consenti|applica|abbonati|prenota
rispondi|condividi|inoltra|invita|chiama|esci|spegni|riavvia|installa|disinstalla|disattiva
excluir|apagar|remover|mover para (?:a )?lixeira|nao salvar|redefinir|substituir|sim|aceitar|assinar|compartilhar|encaminhar|convidar|ligar|sair
verwijderen|verwijder|naar prullenmand.*|niet bewaren|vervangen|doorgaan|bevestigen|accepteren|toestaan|toepassen|abonneren|boeken
antwoorden|delen|doorsturen|uitnodigen|bellen|uitloggen|log uit|zet uit|herstart|installeren|uitschakelen
""")

SENDING = _any(r"""
message|email|e-mail|mail|text|tell|write (?:to|back)|comment|chat|dm|send|post|publish|reply|answer|tweet|submit|share|forward|invite
envoie|envoyer|ecris|ecrire|dis|reponds|repondre|publie|publier|poste|partage
envia|enviar|escribe|escribir|dile|responde|publica|publicar|comparte|manda|mandar
schick|schicke|sende|schreib|schreibe|sag|antworte|veroffentliche|poste|teile
invia|scrivi|rispondi|pubblica|condividi|envie|escreva|responda|publique
stuur|verstuur|schrijf|zeg|antwoord|plaats|deel
""")

# "Tell me when...", "whenever X happens, do Y": a request that is meant to go on.
STANDING = _any(r"""
when|whenever|as soon as|once|until|every time|each time|if|keep|monitor|watch|watching
quand|des que|a chaque fois|tant que|si|surveille|cuando|cada vez|en cuanto|vigila|wenn|sobald|jedes mal|solange|falls
quando|appena|ogni volta|se|sempre que|assim que|wanneer|zodra|telkens|als
""")
