# Tests de MultiDOS V86

À faire après chaque nouvelle version, dans la VM de test, en démarrant sur le
choix **MULTIDOS** du menu. Compte une dizaine de minutes.

Au lancement, vérifie la version affichée (`MultiDOS V86 0.x`).

Les programmes de test sont dans ce dossier :

| Programme | Ce qu'il fait |
|---|---|
| `ISV86` | Dit si DOS tourne en mode réel ou sous un moniteur V86 |
| `MEMFREE` | Affiche le plus grand bloc de mémoire conventionnelle libre |
| `COUNT` | Compte à l'écran ; `x` pour arrêter |
| `READLN` | Lit une ligne au clavier et la réaffiche |
| `KEYS` | Affiche les codes reçus du clavier (Échap deux fois pour quitter) |
| `MDTEST` | Tests automatiques avec journal dans `C:\MDTEST.LOG` (voir plus bas) |
| `LOOP` | Copie et compare des fichiers en boucle sur `C:` et `D:` (affiche `.`) |
| `LOOP2` | Pareil sur un autre fichier (affiche `+`) |

`LOOP` et `LOOP2` écrivent dans `C:\TEMP` (qui doit exister) et à la racine de
`D:`. Ils affichent `*** DIFFERENCE ***` si une copie est fausse. Ctrl+C les
arrête ; réponds `O` à « Terminer le fichier de commandes ».

## 1. Une seule console

1. `ISV86` → « Mode V86 ».
2. `MEMFREE` → environ 590 Ko.
3. `DIR`, `MEM`, `EDIT` (ouvrir, taper, quitter) : comme d'habitude.
4. Le curseur clignote juste après l'invite.

## 2. Consoles

1. Ctrl+Alt+F2 → « MultiDOS V86 - console 2 », curseur après l'invite.
2. `MDV86 /S` → « Consoles actives : 1 2 ».
3. Ctrl+Alt+F1 → l'écran de la console 1 revient tel quel.
4. Ctrl+Alt+F3, puis `EXIT` → retour à une autre console ; `MDV86 /S` ne liste
   plus la 3.
5. `MDV86 /N` ouvre une console ; `MDV86 /F 1` revient à la 1.

## 3. En même temps

1. Console 2 : `COUNT`. Ctrl+Alt+F1, attends 10 s, Ctrl+Alt+F2 : le compteur a
   avancé pendant ton absence. `x` pour l'arrêter.
2. Console 2 : `LOOP2`. Console 3 : `LOOP`. Console 1 : `DIR /S C:\DOS`.
   Passe d'une console à l'autre pendant une minute.
3. Arrête `LOOP` et `LOOP2` par Ctrl+C : moins de 5 s chacun.
4. Console 1 : `CHKDSK C:` puis `CHKDSK D:` → aucune erreur.

## 4. Clavier

1. Dans chaque console, tape `\ | [ ] { } @ #` et des lettres accentuées.
2. Verr Maj dans une console, Ctrl+Alt+F2 : Verr Maj est toujours actif
   (les verrouillages sont communs).
3. `KEYS`, puis une touche qui pose problème : note les codes (une photo
   suffit). Fais la même chose sur le choix **NORMAL** du menu pour comparer.
4. Ctrl+Alt+Suppr → la machine redémarre.

## 5. MDTEST, le journal à m'envoyer

`MDTEST` fait une série de mesures et les écrit à la fin de `C:\MDTEST.LOG` :
console et consoles actives, mémoire libre, ligne A20, vitesse, une ligne à
recopier au clavier (lue par DOS, comme à l'invite), Ctrl+C. Plusieurs consoles
peuvent écrire dans le même journal.

1. Choix **NORMAL** du menu : `MDTEST` (pour comparer).
2. Choix **MULTIDOS** : `MDTEST` dans la console 1, puis dans la console 2.
3. `MDTEST /V` (vitesse seule, 2 s) dans la console 1, puis aussitôt
   Ctrl+Alt+F2 et `MDTEST /V` dans la console 2 : la mesure de la console 1
   doit être plus basse que quand elle tourne seule (elle partage le
   processeur), sans tomber à presque rien.
4. Envoie-moi `C:\MDTEST.LOG` (copie-le sur `D:` s'il le faut).

À la question « recopiez exactement la ligne », tape-la telle quelle ; une
erreur de frappe sera signalée comme une différence (avec la position et les
codes attendu et reçu), donc dis-le-moi si tu en fais une.

## Ce qu'il faut m'envoyer en cas de problème

- La version affichée au lancement.
- Les étapes exactes (console, commande, touches).
- Si l'écran devient rouge : une photo des deux lignes du haut.
- Pour un problème de touche : la sortie de `KEYS` sur NORMAL et sur MULTIDOS.
