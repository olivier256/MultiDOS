# MultiDOS

Plusieurs consoles DOS sur une seule machine : **Ctrl+Alt+F1 à F4** pour passer
de l'une à l'autre, comme les consoles virtuelles de Linux. Chaque console a son
propre COMMAND.COM et se croit seule sur la machine.

Le projet avance en deux pistes :

| Dossier | Piste | État |
|---------|-------|------|
| `rm16/` | **Mode réel, sans V86** : un TSR posé sur un DOS existant | v0.2 : bascule entre 4 consoles |
| `v86/`  | **Moniteur 386 en mode V86** : vrai multitâche, une machine virtuelle par console | à venir |

`rm16/` sert à comprendre DOS de l'intérieur. Ce savoir sera repris par la
version V86, après quoi ce dossier pourra disparaître.

## Utilisation (rm16, v0.2)

```
MULTIDOS            installe, partitions de taille automatique
MULTIDOS 128        partitions de 128 Ko pour les consoles 2 à 4
LH MULTIDOS         installe en mémoire supérieure
MULTIDOS /Q         désinstalle (depuis la console 1)
```

- **Ctrl+Alt+F1** : la console d'origine (celle où MULTIDOS a été lancé)
- **Ctrl+Alt+F2 à F4** : les autres consoles. La première fois, la console est
  créée et un nouveau COMMAND.COM (celui de `COMSPEC`) y démarre.
- **EXIT** dans une console 2 à 4 la ferme et ramène à la console 1. Le
  raccourci la recrée ensuite.
- **MULTIDOS /Q**, depuis la console 1, ferme les consoles 2 à 4 (les programmes
  qui y tournent sont arrêtés net), rend toute la mémoire et restaure les
  interruptions. Il refuse si un programme chargé après MultiDOS a détourné
  les mêmes interruptions : décharge-le d'abord.

### Mémoire

Avec HIMEM.SYS, les sauvegardes des consoles (écrans, état de DOS, vecteurs)
vont en **XMS** (environ 38 Ko), et le résident ne fait plus que **3 Ko**.
Sans XMS, elles restent en mémoire conventionnelle et le résident fait 45 à
55 Ko.

`LH MULTIDOS` place le résident en mémoire supérieure, ainsi que les petits
blocs de démarrage des consoles (moins de 1 Ko chacun). Les partitions des
consoles restent toujours en mémoire conventionnelle. Il faut environ 6 Ko libres
en mémoire supérieure. Si `MEM /F` en montre trop peu, sur une carte VGA, on
peut récupérer 32 Ko en ajoutant `I=B000-B7FF` à la ligne d'EMM386.

### Ce que chaque console a en propre

- son écran texte et la position du curseur ;
- son **répertoire courant** sur chaque lecteur (`CD` dans une console ne change
  rien dans les autres) ;
- sa **mémoire** : une partition de la mémoire conventionnelle, les autres lui
  sont invisibles ;
- ses **vecteurs d'interruption** : un programme qui détourne une interruption
  ne le fait que dans sa console ;
- l'état interne de DOS (PSP courant, DTA, saisie en cours…).

Le disque est **partagé sans risque** : il n'y a qu'un seul noyau DOS, donc une
seule FAT et un seul cache.

### Limites de la v0.1

- **Une seule console s'exécute à la fois** : les autres sont gelées jusqu'à ce
  qu'on y revienne. Le partage du temps viendra dans une version suivante.
- Mode texte 80×25 uniquement. Un programme graphique en arrière-plan ne
  retrouvera pas son écran.
- La bascule attend un moment sûr (DOS libre ou en attente de touche, BIOS
  disque et vidéo libres). Un programme qui monopolise DOS retarde la bascule.
- Les TSR chargés **après** MULTIDOS n'existent que dans leur console. Leur
  mémoire est récupérée quand on ferme la console (EXIT), sauf pour la
  console 1.
- **DOSKEY** doit être chargé **après** MULTIDOS. Chargé avant, il serait
  partagé par toutes les consoles et mélangerait leurs saisies : MULTIDOS refuse
  alors de s'installer. Dans AUTOEXEC.BAT, mets `MULTIDOS` puis `DOSKEY`, et
  lance `DOSKEY` dans chaque autre console : chacune aura son historique.
- Un TSR chargé **en mémoire supérieure** dans une console 2 à 4 n'est pas
  récupéré quand on la ferme.

### Configurations testées

- **MS-DOS 6.22** français (QEMU) avec HIMEM, EMM386, SMARTDRV, RAMDRIVE,
  DISPLAY.SYS, KEYB FR et DOSKEY, chargé en bas et avec LH.
- **FreeDOS** (noyau et FreeCOM compilés depuis leurs sources, QEMU).

## Compilation

Les sources sont écrites pour **Turbo Assembler** (TASM 4.x ou 5.x, avec
TLINK). Dans la VM DOS, avec TASM et TLINK dans le PATH :

```
cd RM16
BUILD
```

ce qui revient à :

```
tasm /m multidos.asm
tlink /t multidos.obj
```

`/m` autorise plusieurs passes (références en avant) et `/t` produit un `.COM`.
Le TLINK de Turbo C 2.0 convient aussi.

Les binaires (`rm16/MULTIDOS.COM` et ceux de `rm16/tests/`) sont fournis déjà
compilés : il suffit de les copier dans la VM.

## Programmes de test (`rm16/tests/`)

| Programme | Rôle |
|-----------|------|
| `COUNT.COM` | Compteur sans fin (une touche l'arrête). Lance-le, change de console, reviens : il repart où il en était. |
| `READLN.COM` | Lit une ligne avec INT 21h/0Ah. Teste la bascule pendant que DOS attend une saisie. |
| `MEMFREE.COM` | Affiche le plus grand bloc mémoire libre, pour vérifier les partitions. |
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
5. **La mémoire** : chaque console a une partition. Les blocs libres des autres
   partitions sont « garés » (attribués à MULTIDOS dans la chaîne des MCB) pour
   que DOS ne puisse pas les donner.

La bascule a lieu dans l'interruption horloge (INT 08h) quand DOS est libre, ou
dans INT 28h quand DOS attend une touche. Une nouvelle console démarre à partir
d'un instantané de l'état DOS pris à l'installation, avec son propre PSP racine,
puis lance COMMAND.COM par INT 21h/4B00h.
