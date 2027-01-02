# MultiDOS

Plusieurs consoles DOS sur une seule machine : **Ctrl+Alt+F1 à F4** pour passer
de l'une à l'autre, comme les consoles virtuelles de Linux. Chaque console a son
propre COMMAND.COM et se croit seule sur la machine.

Le projet avance en deux pistes :

| Dossier | Piste | État |
|---------|-------|------|
| `rm16/` | **Mode réel, sans V86** : un TSR posé sur un DOS existant | v0.3 : 4 consoles, chacune avec toute la mémoire |
| `v86/`  | **Moniteur 386 en mode V86** : vrai multitâche, une machine virtuelle par console | à venir |

`rm16/` sert à comprendre DOS de l'intérieur. Ce savoir sera repris par la
version V86, après quoi ce dossier pourra disparaître.

## Utilisation (rm16, v0.3)

```
MULTIDOS            installe
LH MULTIDOS         installe en mémoire supérieure
MULTIDOS /Q         désinstalle (depuis la console 1)
```

MultiDOS a besoin de **HIMEM.SYS** (mémoire XMS).

- **Ctrl+Alt+F1** : la console d'origine (celle où MULTIDOS a été lancé)
- **Ctrl+Alt+F2 à F4** : les autres consoles. La première fois, la console est
  créée et un nouveau COMMAND.COM (celui de `COMSPEC`) y démarre.
- **C:\MULTI.BAT** : s'il existe, est exécuté (à la manière de `COMMAND.COM /K`)
  à l'ouverture de chaque console 2 à 4. C'est l'endroit idéal pour charger
  DOSKEY et TABKEY — sans `LH` : en mémoire conventionnelle, ils
  disparaissent avec la console, sans fuite de mémoire supérieure. Si le
  fichier n'existe pas, la console s'ouvre normalement.
- **EXIT** dans une console 2 à 4 la ferme et ramène à la console 1. Le
  raccourci la recrée ensuite.
- **MULTIDOS /Q**, depuis la console 1, ferme les consoles 2 à 4 (les programmes
  qui y tournent sont arrêtés net), rend toute la mémoire et restaure les
  interruptions. Il refuse si un programme chargé après MultiDOS a détourné
  les mêmes interruptions : décharge-le d'abord.

### Mémoire

Chaque console dispose de **toute la mémoire conventionnelle libre** : environ
590 Ko sur une configuration MS-DOS 6.22 classique. À chaque bascule, MultiDOS
recopie cette zone en XMS pour la console qu'on quitte, et recharge celle de la
console qu'on retrouve. Sur un Pentium, la copie ne se voit pas.

- **XMS** : environ 600 Ko par console plus 40 Ko d'état, soit 2,4 Mo pour les 4.
- **Résident** : 6 Ko. Avec `LH MULTIDOS`, il va en mémoire supérieure, et la
  console 1 garde exactement la mémoire qu'elle avait avant l'installation. Si
  `MEM /F` montre moins de 6 Ko libres en mémoire supérieure, on peut récupérer
  32 Ko sur une carte VGA en ajoutant `I=B000-B7FF` à la ligne d'EMM386.
- **MultiDOS doit être chargé en dernier** dans AUTOEXEC.BAT (seul DOSKEY vient
  après). Tout ce qui est chargé après lui en mémoire conventionnelle
  appartient à la console 1 seulement : un KEYB chargé après MultiDOS
  n'existerait pas dans les autres consoles.

### Ce que chaque console a en propre

- son écran texte et la position du curseur ;
- son **répertoire courant** sur chaque lecteur (`CD` dans une console ne change
  rien dans les autres) ;
- sa **mémoire** : toute la mémoire conventionnelle libre, échangée avec la
  XMS à chaque bascule ;
- ses **vecteurs d'interruption** : un programme qui détourne une interruption
  ne le fait que dans sa console ;
- l'état interne de DOS (PSP courant, DTA, saisie en cours…).

Le disque est **partagé sans risque** : il n'y a qu'un seul noyau DOS, donc une
seule FAT et un seul cache.

### Limites

- **Une seule console s'exécute à la fois** : les autres sont gelées jusqu'à ce
  qu'on y revienne. C'est le prix de « toute la mémoire pour chacune » : faire
  tourner les consoles en même temps imposerait de recopier 600 Ko à chaque
  tranche de temps. Le vrai multitâche est l'objet de la piste V86.
- Mode texte 80×25 uniquement. Un programme graphique en arrière-plan ne
  retrouvera pas son écran.
- La bascule attend un moment sûr (DOS libre ou en attente de touche, BIOS
  disque et vidéo libres). Un programme qui monopolise DOS retarde la bascule.
- Les TSR chargés **après** MULTIDOS n'existent que dans leur console, et
  disparaissent avec elle quand on la ferme (EXIT).
- **DOSKEY** doit être chargé **après** MULTIDOS. Chargé avant, il serait
  partagé par toutes les consoles et mélangerait leurs saisies : MULTIDOS refuse
  alors de s'installer. Dans AUTOEXEC.BAT, mets `MULTIDOS` puis `DOSKEY`, et
  lance `DOSKEY` dans chaque autre console : chacune aura son historique.
- Un TSR chargé **en mémoire supérieure** dans une console 2 à 4 n'est pas
  récupéré quand on la ferme.

### Configurations testées

- **MS-DOS 6.22** français (QEMU) avec HIMEM, EMM386, SMARTDRV, RAMDRIVE,
  DISPLAY.SYS, KEYB FR et DOSKEY, chargé en bas et avec LH.
- **86Box** (P166 MMX) avec la même installation : v0.2 ; v0.3 à confirmer.
- FreeDOS jusqu'à la v0.2 ; pas encore la v0.3, faute de pilote XMS dans
  l'environnement de test.

## Compilation

Les sources sont écrites pour **Microsoft Macro Assembler 6.00** (ML, avec le
LINK 5.x qui l'accompagne). Dans la VM DOS, avec ML et LINK dans le PATH :

```
cd RM16
BUILD
```

ce qui revient, pour chaque programme, à :

```
ml /c multidos.asm
link /tiny multidos.obj,multidos.com,nul,,nul;
```

Les binaires (`rm16/MULTIDOS.COM` et ceux de `rm16/tests/`) sont fournis déjà
compilés : il suffit de les copier dans la VM. Jusqu'à la v0.3, les sources
étaient pour Turbo Assembler (voir l'historique Git) ; le code produit est le
même.

## Programmes de test (`rm16/tests/`)

| Programme | Rôle |
|-----------|------|
| `COUNT.COM` | Compteur sans fin (une touche l'arrête). Lance-le, change de console, reviens : il repart où il en était. |
| `READLN.COM` | Lit une ligne avec INT 21h/0Ah. Teste la bascule pendant que DOS attend une saisie. |
| `MEMFREE.COM` | Affiche le plus grand bloc mémoire libre de la console. |
| `SDAINFO.COM` | Affiche l'adresse et les tailles de la SDA de DOS (INT 21h/5D06h). |

## Comment ça marche (rm16)

Un seul DOS tourne. À chaque bascule, MULTIDOS échange tout ce que DOS
considère comme « propre à une instance » :

1. **La SDA** (Swappable Data Area, INT 21h/5D06h) : seulement la partie
   minimale si DOS est libre, toute la zone (piles internes comprises) si DOS
   est en train d'attendre une touche. Dans ce cas, on échange aussi le tampon
   de saisie de INT 21h/0Ah, que MS-DOS 4 à 6 range juste avant la SDA
   (DS:01FBh), hors de la zone annoncée par 5D06h.
2. **La CDS** (répertoires courants, via la liste des listes, INT 21h/52h).
3. **La table des vecteurs** (0000:0000, 1 Ko).
4. **La zone BIOS vidéo** (0040:0049) et la mémoire écran.
5. **La zone des consoles** : la mémoire conventionnelle libre au moment de
   l'installation, chaîne des MCB comprise, recopiée en XMS. Pendant la copie,
   le pilote XMS peut réautoriser les interruptions : MultiDOS installe donc
   d'abord une table de vecteurs « propre », qui ne pointe sur aucun code de la
   zone, et ne remet celle de la console cible qu'à la fin.

La v0.2 (dans l'historique Git) utilisait à la place des partitions fixes, sans
besoin de XMS : chaque console avait alors environ 150 Ko.

La bascule a lieu dans l'interruption horloge (INT 08h) quand DOS est libre, ou
dans INT 28h quand DOS attend une touche. Une nouvelle console démarre à partir
d'un instantané de l'état DOS pris à l'installation, avec son propre PSP racine,
puis lance COMMAND.COM par INT 21h/4B00h.
