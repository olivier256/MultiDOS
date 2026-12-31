# MultiDOS V86

La piste 2 de MultiDOS : un moniteur 386 en mode protégé, qui fait tourner DOS
dans une machine virtuelle V86. Depuis le jalon V2, plusieurs
machines tournent **en même temps**.

## État : jalon V2 (plusieurs consoles en même temps)

Jusqu'à **4 consoles**, chacune avec son COMMAND.COM, qui tournent **en même
temps** : un COUNT continue de compter dans la console 2 pendant qu'on
assemble un programme dans la console 1.

```
MDV86               installe le moniteur (jusqu'au prochain redémarrage)
MDV86 /N            ouvre une nouvelle console et la met au premier plan
MDV86 /F n          met la console n au premier plan
MDV86 /S            état des consoles
Ctrl+Alt+F1..F4     met la console 1..4 au premier plan (la crée si besoin)
Ctrl+Alt+Suppr      redémarre la machine (c'est le moniteur qui le fait)
EXIT                (dans les consoles 2 à 4) ferme la console
TESTS\ISV86         dit si DOS tourne en mode réel ou sous un moniteur V86
```

Chaque console a sa propre mémoire conventionnelle (environ 588 Ko libres),
son écran, son répertoire courant par lecteur, ses vecteurs d'interruption
et son état DOS. Le disque, les fichiers ouverts, la mémoire XMS, l'horloge
et les pilotes chargés avant MDV86 sont communs.

### Prérequis

- Un 386 ou plus (cible : 486).
- **HIMEM.SYS**, mais **pas EMM386** ni aucun autre gestionnaire qui met déjà le
  processeur en mode V86 : MDV86 le détecte et refuse de s'installer.
- MDV86 doit être le **dernier programme résident** chargé en mémoire
  conventionnelle, et **DOSKEY doit venir après** (sinon il serait partagé par
  toutes les consoles : MDV86 refuse alors de s'installer).
- `SHELL=... /E:1024` dans CONFIG.SYS : chaque console reçoit une copie de
  l'environnement.

Le dossier `config/` contient un CONFIG.SYS et un AUTOEXEC.BAT avec un menu de
démarrage : **NORMAL** (ta configuration habituelle, avec EMM386, choisie
automatiquement après 5 secondes) et **MULTIDOS** (sans EMM386, qui lance
MDV86 à la fin d'AUTOEXEC.BAT, puis DOSKEY). Le programme est attendu en
`C:\MULTIDOS\V86\MDV86.EXE`.

### Testé (ton image MS-DOS 6.22, choix MULTIDOS du menu)

La liste des tests à refaire à chaque version, et les programmes qui vont
avec, sont dans `tests/` (voir `tests/TESTS.md`).

Dans QEMU (BIOS SeaBIOS) :

- V1 : DOS, DOSKEY, KEYB FR (disposition Mac), DISPLAY.SYS, RAMDRIVE /E,
  SMARTDRV, MEM, CHKDSK, EDIT, ML et LINK, COUNT, READLN, MEMFREE.
- V2 :
  - Ctrl+Alt+F2/F3, `MDV86 /N`, `/F`, `/S`, EXIT d'une console ;
  - COUNT dans la console 2 qui avance pendant que la console 1 est au premier
    plan (environ 1 000 par seconde dans les deux cas) ;
  - deux boucles de copies + FC dans les consoles 2 et 3 pendant que la
    console 1 fait des DIR et un MEM : aucune différence, puis CHKDSK C: sans
    erreur ;
  - ML + LINK dans la console 1 pendant qu'un COUNT tourne dans la console 2 ;
  - EDIT dans la console 2, aller-retour vers la console 1, retour dans EDIT
    intact.

Dans 86Box (A-Trend ATC-1762, BIOS Award 4.50G, 486DX2-66, 8 Mo, ET4000 : la
même carte mère que ta VM de test) : curseur à sa place dans chaque console,
Ctrl+Alt+F1/F2, LOOP dans la console 1 et LOOP2 dans la console 2 en même
temps, Ctrl+C dans les deux, puis CHKDSK sans erreur.

**Non testé ici** : Microsoft C (CL), qui plante dans QEMU **même en mode
réel, sans MultiDOS**. À vérifier dans 86Box.

**À savoir sur LINK 5.13** : dans la configuration sans EMM386, il se bloque
dans deux cas, **même en mode réel, sans MultiDOS** (constaté dans QEMU) :
quand SMARTDRV est chargé en mémoire conventionnelle, et pour lier MDV86.OBJ
lui-même. C'est pourquoi le choix MULTIDOS du menu ne charge pas SMARTDRV.
Pour recompiler MDV86, démarre plutôt sur le choix NORMAL.

### Limites du jalon V2

- **Clavier (bug ouvert)** : quand une autre console travaille, le clavier de
  la console au premier plan peut se dérégler (touche Maj vue comme enfoncée,
  plus aucun caractère produit). Ctrl+Alt+F3 puis retour le débloque. Détails,
  pistes et prochaine étape dans `REPRISE.md` à la racine.

- **On ne peut pas désinstaller le moniteur**, ni fermer la console 1.
- **Ctrl+C** : avec `BREAK=OFF` (la valeur par défaut de DOS), DOS ne regarde
  Ctrl+C qu'à certains moments, et dans une boucle de copies il peut falloir
  plusieurs dizaines de secondes. Avec `BREAK=ON` (mis dans le choix MULTIDOS
  du CONFIG.SYS fourni), il le regarde à chaque appel : 2 à 3 s, même avec
  plusieurs consoles.
- Les pilotes et TSR chargés **avant** MDV86 sont partagés ; ceux qui gardent
  un état par utilisateur (DOSKEY, par exemple) doivent être chargés après,
  dans chaque console.
- Pas de mémoire supérieure, pas d'EMS (jalons V5 et V6).
- Les programmes qui passent eux-mêmes en mode protégé ne marchent pas
  (DOS/4GW, DPMI, VCPI, Windows standard ou étendu). INT 15h/89h répond
  « impossible ».
- Modes graphiques : seul le mode texte 80x25 est virtualisé ; un programme
  graphique dans une console en arrière-plan écrirait dans le vrai écran.

## Comment ça marche

`MDV86.EXE` contient deux segments :

- **LOADER** (16 bits, mode réel) : vérifie le processeur, l'absence d'EMM386
  et la présence de HIMEM, mesure la mémoire (INT 15h/E801h), réserve et
  verrouille un bloc XMS, y copie le moniteur, ouvre la ligne A20, reprogramme
  le PIC et passe en mode protégé.
- **MON** (32 bits, mode protégé) : construit la pagination (identité sur toute
  la mémoire), la table des interruptions et la TSS, puis revient dans le
  chargeur **au même endroit, mais en mode V86**. Le chargeur se termine
  normalement : le moniteur reste dans son bloc XMS.

Ensuite, le moniteur ne reprend la main que sur trois sortes d'événements :

1. **Les instructions que le mode V86 interdit** (faute de protection) :
   CLI, STI, PUSHF, POPF, INT n, IRET, HLT. Le moniteur les émule avec un
   indicateur d'interruptions **virtuel** : quand DOS fait CLI, seules les
   interruptions *vers DOS* sont retenues, le vrai processeur continue de les
   recevoir. C'est ce qui permettra de faire tourner plusieurs machines.
2. **Les interruptions matérielles.** Le PIC envoie les IRQ 0-15 sur les
   vecteurs 50h-5Fh, pour ne pas les confondre avec les exceptions du
   processeur. Le moniteur les renvoie vers les vecteurs habituels de DOS
   (08h-0Fh, 70h-77h), tout de suite ou dès que DOS refait STI.
3. **Quelques ports interceptés** : 20h, 92h, 60h et 64h, par lesquels HIMEM ouvre et
   ferme la ligne A20 (et 60h pour repérer Ctrl+Alt+F1..F4), 3D4h et 3D5h
   (curseur et début de l'écran, propres à chaque console). Le moniteur garde l'A20 réelle ouverte (il vit
   au-dessus de 1 Mo) et simule l'A20 fermée par la pagination : la zone
   1 Mo..1 Mo+64 Ko retombe alors sur 0..64 Ko.

HIMEM, en mode V86, fait ses copies de mémoire étendue par **INT 15h/87h** :
le moniteur les exécute lui-même.

### Plusieurs consoles

Chaque console a sa table des pages des 4 premiers Mo : sa mémoire
conventionnelle au-dessus de MDV86 et sa mémoire vidéo sont des pages à elle
(prises dans le bloc XMS du moniteur) ; le reste (DOS, pilotes, zone BIOS,
mémoire haute) est commun. La console au premier plan voit le vrai écran,
les autres un tampon ; changer de premier plan échange les deux.

L'horloge (IRQ 0) donne la main tour à tour aux consoles, mais seulement à un
moment sûr : interruptions virtuelles autorisées, DOS libre (InDOS = 0) ou au
repos dans INT 28h, pas d'erreur critique en cours, BIOS vidéo et disque
libres, aucune IRQ en cours de traitement. À chaque changement, le moniteur
échange l'état DOS (la zone de données échangeable obtenue par INT 21h/5D06h,
la table des répertoires courants), la table des vecteurs et la partie
clavier/vidéo de la zone BIOS. Les touches (IRQ 1) ne vont qu'à la console au
premier plan.

**Clavier.** Le moniteur lit lui-même chaque octet du clavier dès l'IRQ 1 et
acquitte aussitôt le contrôleur d'interruptions ; les octets attendent dans
une file et la console du premier plan les reçoit par une IRQ 1 *virtuelle*
(ports 60h et 64h simulés, fin d'interruption sur le port 20h interceptée).
Sans cela, une IRQ 1 en attente bloquait l'IRQ 14 du disque : la console qui
attendait son disque ne finissait jamais (blocage constaté dans 86Box). Le
moniteur suit aussi lui-même l'état de Ctrl et Alt pour repérer
Ctrl+Alt+F1..F4, et la touche F du raccourci n'est pas transmise.
Une relecture du port 60h en dehors de l'IRQ ne prend l'octet suivant de la
file que si la console vient de voir, au port 64h, qu'un octet était prêt :
sinon c'est le gestionnaire du clavier qui relit l'octet courant après sa fin
d'interruption, et lui donner le suivant inversait les octets (Alt droite lue
comme Alt gauche, qui restait ensuite enfoncée).
Enfin, on ne quitte jamais la console du premier plan pendant que son
gestionnaire du clavier tourne, jusqu'à son IRET (et non seulement jusqu'à sa
fin d'interruption) : KEYB remet à zéro l'indicateur du préfixe E0 après la fin
d'interruption, et une autre console qui tournait à ce moment-là pouvait faire
perdre ou garder ce préfixe à tort (Alt droite prise pour Alt gauche, Maj
droite restée enfoncée).

**Consoles au repos.** Une console en arrière-plan qui attend une touche
(DOS dans une fonction de lecture du clavier, ou DOSKEY qui interroge le
clavier en boucle) cède son tour dès qu'elle entre dans INT 28h : les consoles
qui travaillent ont alors presque tout le processeur. La console du premier
plan, elle, garde son tour normal : la céder à chaque INT 28h mélangeait les
touches tapées vite avec Option droite (`\ | [ ]`).

**Verrouillages.** Maj, Num et Défil sont ceux du clavier, donc communs à
toutes les consoles (comme les voyants).

**Ligne A20.** Chaque console a la sienne (DOS la ferme pendant que les
programmes tournent et la rouvre à chaque appel). Comme l'état de HIMEM est
commun à toutes les consoles, MDV86 détourne le point d'entrée XMS (en suivant
la chaîne des détournements déjà posés) : les fonctions 03h-07h sont traitées
par le moniteur, console par console ; les autres vont à HIMEM.

Les commandes `MDV86 /N /F /S`, la fin d'une console et les fonctions A20 de
XMS passent par un appel au moniteur : INT 15h, AX = 4D44h, BX = fonction.

En cas d'erreur grave, le moniteur affiche sur les deux premières lignes de
l'écran, en rouge, le vecteur, l'adresse CS:IP et les octets à cette adresse,
puis arrête la machine.

## Compilation

Avec Microsoft Macro Assembler 6.00 (ML et son LINK 5.13) :

```
BUILD
```

ce qui revient à :

```
ml /c mdv86.asm
link /nologo mdv86.obj,mdv86.exe,nul,,nul;
```
