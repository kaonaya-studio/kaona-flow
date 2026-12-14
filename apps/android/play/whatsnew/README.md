# Notes de version Google Play (« Nouveautés »)

Textes de la prochaine version envoyée sur la piste alpha : `en-US.txt` et `fr-FR.txt`, 500 caractères
au plus chacun (limite de Play). `KaonaPlayNotesTest` vérifie la longueur et les deux erreurs des notes
de la 243.

## Pourquoi

Les notes envoyées avec la 2.4.3 (243) étaient inexactes : elles annonçaient un presse-papiers
« dans les deux sens, par votre compte Kaona ». La 243 n'envoyait que du téléphone vers l'ordinateur,
et l'appairage passe par le QR code du relais affiché sur l'ordinateur, pas par le compte. Play ne
permet pas de remplacer les notes d'une version déjà sur la piste : elles sont corrigées avec la 2.4.4
(244), qui ajoute la réception des éléments de l'ordinateur.

## Envoi

L'envoi reste manuel, avec le script de kaona-studio, par exemple :

```powershell
node ..\kaona-studio\scripts\play-upload.mjs --app flow --version-code 244 --track alpha `
  --notes (Get-Content apps\android\play\whatsnew\en-US.txt -Raw).Trim() `
  --notes-fr (Get-Content apps\android\play\whatsnew\fr-FR.txt -Raw).Trim()
```
