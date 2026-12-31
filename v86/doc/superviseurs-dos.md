# Faire tourner plusieurs DOS à la fois

### Les superviseurs V86, racontés à partir de MultiDOS

*Un livret pour un profane motivé. Il suppose qu'on sait ce qu'est un octet,
un registre et une interruption, et qu'on a déjà tapé `DIR` ; rien de plus.*

---

## Table des matières

- [Avant-propos](#avant-propos)
- [Chapitre 1. Ce que DOS ne sait pas faire, et pourquoi](#chapitre-1-ce-que-dos-ne-sait-pas-faire-et-pourquoi)
- [Chapitre 2. Le mode V86 : un 8086 dans une cage](#chapitre-2-le-mode-v86--un-8086-dans-une-cage)
- [Chapitre 3. Écrire un moniteur](#chapitre-3-écrire-un-moniteur)
- [Chapitre 4. Plusieurs DOS sur un seul DOS](#chapitre-4-plusieurs-dos-sur-un-seul-dos)
- [Chapitre 5. Le clavier, l'écran et la ligne A20](#chapitre-5-le-clavier-lécran-et-la-ligne-a20)
- [Chapitre 6. Journal de bord : dix bugs et ce qu'ils enseignent](#chapitre-6-journal-de-bord--dix-bugs-et-ce-quils-enseignent)
- [Chapitre 7. La méthode : tester un système qu'on ne voit pas](#chapitre-7-la-méthode--tester-un-système-quon-ne-voit-pas)
- [Annexe A. Aide-mémoire](#annexe-a-aide-mémoire)
- [Annexe B. Pour aller plus loin](#annexe-b-pour-aller-plus-loin)

---

## Avant-propos

MultiDOS est né d'une question simple : « Ce serait dur, de faire un DOS avec
plusieurs consoles, comme sous Linux ? » On appuie sur Ctrl+Alt+F2, une
deuxième invite `C:\>` apparaît, on y lance une compilation, on revient sur la
première avec Ctrl+Alt+F1, et la compilation continue pendant qu'on édite un
fichier. Chaque console croit être seule sur la machine.

La réponse courte est : oui, c'est dur, mais c'est faisable, et des logiciels
l'ont fait dès la fin des années 1980 (DESQview 386, Windows/386, puis les
« boîtes DOS » de Windows 3.x et 9x). Ils reposent tous sur la même idée : le
**mode virtuel 8086** du processeur 386, et un petit programme qui surveille
tout ce que fait DOS, le **moniteur** (on dit aussi *superviseur* ou, en
anglais, *VMM*, *Virtual Machine Monitor*).

Ce livret raconte comment on construit un tel moniteur, à partir de ce qui a
été fait pour MultiDOS : la théorie, la pratique, et surtout les surprises. Car
la plus grande partie du travail n'a pas consisté à écrire le moniteur, mais à
comprendre pourquoi, une fois écrit, il ne marchait pas : un curseur figé une
ligne trop haut, un disque qui ne répond plus parce qu'on a appuyé sur une
touche, un antislash qui bloque le clavier. Chacun de ces bugs apprend quelque
chose sur le PC, et ils sont racontés au chapitre 6.

Le code de MultiDOS est en assembleur MASM 6.00 et tourne sous MS-DOS 6.22. Il
n'utilise pas les sources de MS-DOS 6.22 (qui ne sont pas publiques), mais on
s'est appuyé à l'occasion sur celles de MS-DOS 4.00, que Microsoft a publiées
sous licence MIT en 2024, pour comprendre certains comportements de DOS.

---

## Chapitre 1. Ce que DOS ne sait pas faire, et pourquoi

### 1.1 Un système pour un seul programme

MS-DOS a été conçu en 1981 pour l'IBM PC et son processeur Intel 8088. Son
modèle est d'une simplicité extrême : **un programme tourne, et il a toute la
machine**. Quand vous tapez `EDIT`, COMMAND.COM charge EDIT en mémoire, lui
donne la main, et attend qu'il rende la main. Pendant ce temps, EDIT peut
écrire directement dans la mémoire de l'écran, parler directement au clavier,
désactiver les interruptions, reprogrammer l'horloge. Rien ne l'en empêche,
parce que le 8088 n'a **aucun mécanisme de protection** : tout programme peut
tout faire.

DOS lui-même n'est pas un « noyau » au sens moderne. C'est plutôt une
bibliothèque de services (ouvrir un fichier, allouer de la mémoire, lire le
clavier) qu'on appelle par l'interruption logicielle `INT 21h`. Il n'y a pas
d'ordonnanceur, pas de notion de processus concurrents, pas de mémoire
protégée.

### 1.2 Le piège de la réentrance

Imaginons qu'on veuille quand même faire tourner deux programmes « en même
temps » : on donne la main à l'un pendant quelques millisecondes, puis à
l'autre, et ainsi de suite, à chaque tic de l'horloge. C'est le principe de
tout système multitâche.

Le problème est que DOS n'est **pas réentrant**. Quand un programme appelle
`INT 21h` pour lire un fichier, DOS range des informations dans des variables
internes : le nom du fichier en cours, le secteur en cours de lecture, le
pointeur vers le tampon du programme, la pile qu'il utilise. Ces variables
existent **en un seul exemplaire**. Si, au milieu de cette lecture, on
interrompt le programme A pour donner la main au programme B, et que B appelle
à son tour `INT 21h`, DOS écrase les variables de A avec celles de B. Quand A
reprend, DOS continue sa lecture avec les données de B. Au mieux, A plante ; au
pire, DOS écrit au mauvais endroit du disque.

Les programmeurs de TSR (les programmes résidents, comme `PRINT` ou les
utilitaires qu'on réveille par une touche) connaissaient bien ce problème. DOS
leur fournit deux outils pour l'éviter :

- **L'indicateur InDOS** : un octet que DOS incrémente en entrant dans `INT
  21h` et décrémente en sortant. S'il vaut 0, DOS est libre ; on peut l'appeler
  sans risque. On obtient son adresse par `INT 21h`, fonction 34h.
- **L'interruption 28h**, dite « DOS au repos » (*idle*) : quand DOS attend une
  touche (par exemple quand COMMAND.COM affiche l'invite), il appelle `INT 28h`
  en boucle. À ce moment, InDOS vaut 1, mais DOS est dans un état où l'on peut
  quand même l'utiliser pour certaines fonctions. C'est ainsi que `PRINT`
  imprime en arrière-plan pendant qu'on tape une commande.

Il existe un troisième indicateur, **ErrorMode**, qui signale que DOS est en
train de traiter une erreur critique (le fameux « Abandon, Reprise,
Ignorer ? »). Pendant ce temps, on ne doit toucher à rien.

> **À retenir.** Un système multitâche bâti sur DOS ne peut changer de
> programme qu'à des **moments sûrs** : quand DOS n'est pas en train de servir
> un appel (InDOS = 0), ou quand il est au repos dans INT 28h. Tout le reste du
> livret tourne autour de cette contrainte.

### 1.3 La zone échangeable

Attendre les moments sûrs ne suffit pas. Même quand DOS est libre, il garde
des informations **propres au programme courant** : le PSP courant (le
« descripteur » du programme), l'adresse du tampon de transfert de disque
(DTA), le répertoire courant de chaque lecteur, le dernier code d'erreur. Si
deux programmes partagent le même DOS, il faut que chacun retrouve **ses**
valeurs quand il reprend la main.

DOS 3.1 et suivants offrent pour cela une fonction peu documentée, mais très
utilisée par les logiciels de réseau et de multitâche : `INT 21h`, fonction
5D06h. Elle renvoie l'adresse et la taille de la **zone de données
échangeable** (*Swappable Data Area*, SDA) : un bloc de mémoire qui contient
tout l'état de DOS qu'il faut sauvegarder et restaurer pour passer d'un
« contexte » à un autre. Elle donne deux tailles :

- une **petite**, qu'il suffit d'échanger quand InDOS vaut 0 ;
- une **grande**, qui comprend en plus les piles internes de DOS et l'état
  d'un appel en cours, à échanger quand InDOS vaut 1.

Dans MS-DOS 6.22, la SDA se trouve dans le segment de données de DOS, à
l'adresse 0116:0320 sur notre machine de test. (Nous verrons qu'en pratique il
vaut mieux toujours échanger la grande zone : DOS y laisse des variables qu'il
ne réinitialise pas.)

S'y ajoutent deux autres tables à échanger :

- la **table des répertoires courants** (*Current Directory Structure*, CDS),
  qui dit, pour chaque lecteur, dans quel répertoire on se trouve. Sans elle,
  un `CD \DOS` dans une console changerait le répertoire de toutes les autres ;
- la **table des vecteurs d'interruption** (IVT), les 1 024 premiers octets de
  la mémoire, qui dit où se trouve le code de chaque interruption. Chaque
  programme peut la modifier (EDIT installe son propre gestionnaire du clavier,
  par exemple), donc chaque console doit avoir la sienne.

### 1.4 Le mur des 640 Ko

Reste la mémoire. Le 8086 calcule ses adresses d'une façon bien à lui : une
adresse est formée d'un **segment** et d'un **décalage** de 16 bits chacun, et
l'adresse réelle vaut `segment × 16 + décalage`. On obtient ainsi 20 bits
d'adresse, soit 1 Mo. IBM a réservé les 384 Ko du haut à la carte vidéo et aux
ROM : il reste **640 Ko de mémoire conventionnelle** pour DOS et les
programmes.

```
 00000 ┌──────────────────────────┐
       │ vecteurs d'interruption  │  1 Ko
 00400 │ zone de données du BIOS  │  256 octets
 00500 │ DOS, pilotes, TSR        │
       │ ...                      │
       │ programmes               │
 A0000 ├──────────────────────────┤  640 Ko
       │ mémoire vidéo            │  (B8000 : l'écran en mode texte)
 C0000 │ ROM des cartes, BIOS     │
 FFFFF └──────────────────────────┘  1 Mo
```

Deux programmes DOS veulent chacun ces 640 Ko, aux **mêmes adresses** : ils
sont tous deux chargés juste après DOS, vers 0B00:0000 par exemple. On ne peut
pas les mettre côte à côte. La première version de MultiDOS (la « piste 1 »,
en mode réel) contournait le problème en **échangeant** la mémoire : au moment
de basculer, elle recopiait les 590 Ko de la console qui partait vers la
mémoire étendue (XMS), et ramenait ceux de la console qui arrivait. Cela
marche, mais une seule console tourne à la fois : celles qu'on ne voit pas
sont figées.

Pour qu'elles tournent vraiment ensemble, il faut que les mêmes adresses
désignent des mémoires **différentes** selon la console. C'est exactement ce
que permet le 386.

---

## Chapitre 2. Le mode V86 : un 8086 dans une cage

### 2.1 Du 286 au 386

Le 80286 (1982) a introduit le **mode protégé** : les segments ne sont plus des
multiples de 16, mais des numéros (des *sélecteurs*) dans une table de
descripteurs qui indique, pour chacun, son adresse de base, sa taille et ses
droits. On accède à 16 Mo, et un programme ne peut plus écrire n'importe où.
Mais les programmes DOS, qui calculent eux-mêmes `segment × 16`, ne
fonctionnent pas en mode protégé. Et le 286 ne savait pas revenir en mode réel
sans être redémarré (on simulait le redémarrage en demandant au contrôleur du
clavier de « tirer » la broche RESET du processeur, une acrobatie restée
célèbre).

Le 80386 (1985) apporte trois choses décisives :

1. un mode protégé **32 bits**, avec des registres et des adresses de 32 bits
   (4 Go) ;
2. la **pagination** : une deuxième traduction d'adresse, par pages de 4 Ko,
   qui permet de faire correspondre n'importe quelle page « vue » par un
   programme à n'importe quelle page de mémoire physique ;
3. le **mode virtuel 8086** (V86), qui est le sujet de ce livret.

### 2.2 Le principe du mode V86

En mode V86, le processeur exécute du code 8086 ordinaire : les adresses se
calculent comme en mode réel (`segment × 16 + décalage`), les programmes DOS
ne voient aucune différence. Mais deux choses ont changé.

**D'abord, la pagination s'applique.** L'adresse « réelle » que calcule le
programme n'est plus une adresse physique, c'est une adresse *linéaire*, que la
pagination traduit. Si l'on donne à chaque console sa propre table des pages,
l'adresse 0B00:0000 désigne une mémoire physique différente dans chaque
console. Le mur des 640 Ko est contourné : chaque console a ses 640 Ko à elle.

**Ensuite, le programme est en cage.** Le code V86 tourne au niveau de
privilège 3, le plus bas. Certaines instructions, dites *sensibles*, ne
s'exécutent plus : à la place, le processeur déclenche une **exception de
protection générale** (#GP, numéro 13) et donne la main au moniteur, qui tourne
au niveau 0. Le moniteur regarde quelle instruction a été tentée, fait ce
qu'il juge bon, puis rend la main au programme après l'instruction. Pour le
programme, tout s'est passé comme si l'instruction avait été exécutée.

Quelles instructions ? Cela dépend d'un champ du registre des indicateurs
(EFLAGS), le **niveau de privilège d'entrée-sortie** (IOPL). Avec IOPL à 0,
comme dans MultiDOS :

| Instruction | Ce qu'elle fait | En mode V86 (IOPL = 0) |
|---|---|---|
| `CLI`, `STI` | interdire, autoriser les interruptions | #GP : le moniteur |
| `PUSHF`, `POPF` | sauver, restaurer les indicateurs | #GP : le moniteur |
| `INT n` | appeler une interruption | #GP : le moniteur |
| `IRET` | revenir d'une interruption | #GP : le moniteur |
| `HLT` | attendre une interruption | #GP : le moniteur |
| `IN`, `OUT` | parler au matériel | selon une table de ports |
| `MOV CR0`, `LGDT`... | réglages du processeur | #GP : interdit |

On voit l'astuce : tout ce qui touche aux **interruptions** passe par le
moniteur. C'est indispensable, car les interruptions sont précisément ce qui
permet au moniteur de garder le contrôle (l'horloge l'appelle 18 fois par
seconde) et de répartir les événements (une touche frappée doit aller à la
bonne console).

Le 386 propose donc une machine **virtuelle** : un 8086 complet, avec sa
mémoire, ses interruptions et ses entrées-sorties, mais dont le moniteur
contrôle chaque contact avec le monde extérieur.

### 2.3 Le drapeau d'interruption virtuel

Prenons `CLI`. En mode réel, cette instruction interdit les interruptions
matérielles : le programme veut ne pas être dérangé pendant quelques
instructions. En mode V86, il est hors de question de laisser un programme
couper les interruptions de la machine réelle : l'horloge du moniteur
s'arrêterait, et avec elle toutes les autres consoles.

Le moniteur tient donc, pour chaque console, un **drapeau d'interruption
virtuel**. `CLI` le met à 0, `STI` le met à 1, `PUSHF` empile les indicateurs
avec ce drapeau virtuel à la place du vrai. Les interruptions réelles
continuent d'arriver au moniteur ; s'il en reçoit une destinée à une console
dont le drapeau virtuel est à 0, il la **met en attente** et ne la livre que
quand la console aura exécuté `STI`.

(Les processeurs Pentium, et certains 486 tardifs, ont des « extensions du
mode virtuel », VME, qui gèrent ce drapeau virtuel en matériel et évitent une
bonne partie des allers-retours vers le moniteur. MultiDOS vise le 486 et ne
s'en sert pas.)

### 2.4 Réfléchir une interruption

Quand une console exécute `INT 21h`, le moniteur reçoit un #GP. Que doit-il en
faire ? Dans le cas général : **exactement ce qu'aurait fait un 8086**. Il
empile, sur la pile de la console, les indicateurs, le segment de code et le
pointeur d'instruction ; il lit dans la table des vecteurs **de la console**
l'adresse du gestionnaire de l'interruption 21h ; il fait repartir la console à
cette adresse. On dit qu'il **réfléchit** l'interruption vers la console.

Le gestionnaire (ici, DOS) s'exécute alors normalement, en mode V86, et finit
par un `IRET`, qui provoque à son tour un #GP : le moniteur dépile les trois
mots et fait repartir la console là où elle avait appelé `INT 21h`.

Cela fait beaucoup d'allers-retours (deux exceptions par appel à DOS, plus une
pour chaque `CLI`, `STI`, `PUSHF`...), et c'est la principale raison pour
laquelle un DOS sous moniteur est un peu plus lent. Mais c'est aussi ce qui
donne au moniteur une **vue complète** sur la console : il voit passer chaque
appel à DOS, chaque appel au BIOS, chaque retour. MultiDOS s'en sert, par
exemple, pour savoir quand une console attend une touche (chapitre 4).

Les interruptions **matérielles** suivent le même chemin. Quand l'horloge
déclenche l'IRQ 0, le processeur appelle le moniteur, qui la réfléchit vers la
console courante comme un `INT 08h` : le BIOS de la console incrémente son
compteur de tics, comme d'habitude.

### 2.5 Les ports d'entrée-sortie

Le PC parle à son matériel par des **ports** : le clavier est aux ports 60h et
64h, le contrôleur d'interruptions aux ports 20h et 21h, la carte vidéo vers
3D4h et 3D5h. En mode V86, les instructions `IN` et `OUT` ne passent pas par
IOPL : le processeur consulte une **table de permission** (*I/O permission
bitmap*) rangée dans une structure appelée TSS. Elle contient un bit par port :
0, l'accès est direct ; 1, il déclenche un #GP.

C'est très pratique : le moniteur laisse passer directement la plupart des
ports (le disque, par exemple, que les consoles se partagent sans problème
puisqu'elles ne s'en servent jamais en même temps) et n'intercepte que ceux
qu'il doit **virtualiser**. MultiDOS en intercepte six :

| Port | Matériel | Pourquoi l'intercepter |
|---|---|---|
| 20h | contrôleur d'interruptions | fin d'interruption du clavier (chapitre 5) |
| 60h, 64h | contrôleur du clavier | touches, ligne A20, raccourcis |
| 92h | « A20 rapide » | ligne A20 (chapitre 5) |
| 3D4h, 3D5h | contrôleur vidéo (CRTC) | curseur et début de l'écran, par console |

### 2.6 Ce que coûte une cage

Il faut aussi reconnaître ce que le mode V86 **ne permet pas**. Un programme
qui veut lui-même passer en mode protégé (DOS/4GW, les extenseurs DPMI,
Windows en mode standard ou étendu) ne le peut plus : il tente `MOV CR0`, et
le moniteur ne peut que refuser. Des normes ont été inventées pour que les
deux cohabitent (VCPI, puis DPMI), mais MultiDOS ne les implémente pas. C'est
aussi pourquoi MultiDOS ne cohabite pas avec EMM386 : EMM386 est lui-même un
moniteur V86 (c'est ainsi qu'il crée la mémoire EMS et les blocs de mémoire
supérieure), et il ne peut y avoir qu'un moniteur à la fois.

---

## Chapitre 3. Écrire un moniteur

### 3.1 Le décor : ce qu'il faut préparer

Pour passer en mode V86, il ne suffit pas de positionner un bit. Le processeur
doit trouver, au moment où une console fait une faute, tout ce qu'il faut pour
appeler le moniteur. Le chargeur de MDV86 (la partie qui tourne en mode réel,
au démarrage) prépare donc :

- **une GDT** (table globale des descripteurs) : quelques segments de 4 Go à
  plat pour le moniteur (code et données), et le descripteur de la TSS ;
- **une IDT** (table des descripteurs d'interruption) : 256 entrées, une par
  numéro d'interruption, qui pointent toutes vers le moniteur ;
- **une TSS** (*Task State Segment*) : le processeur y lit la pile à utiliser
  quand il passe du niveau 3 (la console) au niveau 0 (le moniteur), et c'est
  là que se trouve la table de permission des ports ;
- **des tables des pages** : une par console pour les 4 premiers Mo, partagées
  au-delà.

Le moniteur lui-même est recopié dans la mémoire étendue (au-delà de 1 Mo),
dans un bloc obtenu auprès de HIMEM. Il ne prend ainsi presque rien sur les
640 Ko : MDV86 laisse environ 590 Ko libres dans chaque console.

Puis le chargeur coupe les interruptions, **reprogramme le contrôleur
d'interruptions**, charge la GDT et l'IDT, active le mode protégé et la
pagination, et « revient » dans DOS par un `IRETD` qui a le bit VM positionné
dans les indicateurs empilés : le processeur repart en mode V86, à l'endroit
exact où le chargeur s'était arrêté. DOS continue son chemin sans savoir
qu'il est désormais en cage.

### 3.2 Pourquoi reprogrammer le contrôleur d'interruptions

Le PC a deux contrôleurs d'interruptions Intel 8259 (le PIC maître et
l'esclave), qui traduisent les 16 lignes matérielles (IRQ 0 à 15) en numéros
d'interruption. Le BIOS du PC les a programmés pour envoyer les IRQ 0 à 7 vers
les interruptions 08h à 0Fh.

C'était sans conséquence sur le 8088, mais Intel avait réservé ces numéros aux
**exceptions** du processeur : en mode protégé, 08h est la « double faute »,
0Dh la protection générale, 0Eh le défaut de page. Si on les laissait ainsi,
le moniteur ne saurait pas, quand il reçoit l'interruption 0Dh, s'il s'agit
d'une console qui a tenté `CLI` ou de l'IRQ 5 (la carte son, peut-être). Le
moniteur déplace donc les IRQ : MultiDOS les envoie vers 50h-57h et 58h-5Fh.
Les consoles, elles, continuent de croire que l'horloge est l'interruption 08h :
le moniteur, en réfléchissant, fait la traduction inverse.

### 3.3 Le cycle de vie d'un événement

Tout ce que fait le moniteur commence par un événement : une exception (une
console a tenté une instruction sensible) ou une interruption matérielle. Le
processeur empile l'état de la console sur la pile du moniteur (ses registres
de segment, sa pile, ses indicateurs, son pointeur d'instruction), et saute au
gestionnaire indiqué par l'IDT. Dans MDV86, les 256 gestionnaires sont de
petits bouts de code générés automatiquement, qui empilent leur numéro et
rejoignent un tronc commun.

Le tronc commun fait toujours la même chose :

```
  événement
     │
     ├─ exception 13 (#GP) en V86 ? ── décoder l'instruction :
     │                                 CLI, STI, PUSHF, POPF, INT, IRET,
     │                                 HLT, IN/OUT sur un port intercepté
     │                                 → l'émuler, avancer le pointeur
     │
     ├─ IRQ matérielle ? ───────────── la noter « en attente »
     │                                 (l'horloge : c'est peut-être
     │                                 l'heure de changer de console)
     │
     ├─ livrer les IRQ en attente si la console les accepte
     │  (drapeau d'interruption virtuel à 1)
     │
     ├─ changer de console si c'est le moment et si c'est sûr
     │
     └─ IRETD : retour en mode V86
```

Toute autre exception (une division par zéro dans le moniteur, un défaut de
page, une instruction inconnue) est une erreur grave : le moniteur affiche
alors deux lignes rouges en haut de l'écran, avec le numéro de l'exception,
l'adresse et les octets de l'instruction en cause, et s'arrête. Ces deux
lignes ont été le principal outil de diagnostic du projet.

### 3.4 Les appels au moniteur

Il faut aussi que les programmes puissent **parler** au moniteur : `MDV86 /S`
veut connaître les consoles actives, `MDV86 /N` veut en créer une. MultiDOS
utilise pour cela une convention : `INT 15h` avec AX = 4D44h (« MD » en ASCII)
et un numéro de fonction dans BX. Comme toute instruction `INT` passe par le
moniteur, celui-ci reconnaît cette valeur et répond lui-même, sans réfléchir
l'interruption vers le BIOS. Sans moniteur, le BIOS répond « fonction
inconnue » : c'est ainsi que MDV86 sait s'il est déjà installé.

| BX | Fonction |
|---|---|
| 0 | « es-tu là ? » : AX = 'OK', console courante, premier plan, masque des consoles |
| 1 | nouvelle console |
| 2 | mettre une console au premier plan |
| 3 | fin de la console courante (après `EXIT`) |
| 4 | ligne A20 (voir chapitre 5) |

### 3.5 HIMEM dans la cage

Un cas particulier mérite d'être mentionné : HIMEM.SYS. Ce pilote gère la
mémoire étendue (XMS), au-delà de 1 Mo, et la seule façon pour un programme
DOS d'y lire ou d'y écrire est de lui demander de copier des blocs. En mode
réel, HIMEM passe brièvement en mode protégé pour faire la copie. En mode V86,
il ne le peut plus ; il le sait, et demande alors la copie au BIOS par `INT
15h`, fonction 87h (« copier un bloc de mémoire étendue »). Le moniteur
intercepte cette fonction et fait la copie lui-même, en mode protégé, ce qui
lui est facile. Sans cela, ni SMARTDRV, ni RAMDRIVE /E, ni les commandes qui
utilisent la mémoire étendue ne marcheraient.

C'est le premier jalon de MultiDOS (« V1 ») : un moniteur qui fait tourner
**un seul** DOS en mode V86, de façon parfaitement transparente. Tout DOS doit
y fonctionner : `MEM`, `CHKDSK`, `EDIT`, l'assembleur, SMARTDRV, RAMDRIVE.
C'est un excellent banc d'essai : si quelque chose ne marche pas avec une seule
console, inutile d'aller plus loin.

---

## Chapitre 4. Plusieurs DOS sur un seul DOS

### 4.1 Ce qu'on partage et ce qu'on sépare

Le deuxième jalon (« V2 ») fait tourner plusieurs consoles en même temps.
Première décision : **qu'est-ce qui est commun, et qu'est-ce qui est propre à
chaque console ?**

MultiDOS fait un choix pragmatique : il n'y a **qu'un seul DOS** en mémoire.
Tout ce qui a été chargé avant MDV86 (DOS lui-même, les pilotes de CONFIG.SYS,
les TSR de l'AUTOEXEC.BAT comme KEYB) est commun à toutes les consoles. Ce qui
vient après MDV86 est propre à chaque console.

```
              console 1        console 2        console 3
 adresses   ┌─────────────┐  ┌─────────────┐  ┌─────────────┐
 00000      │ vecteurs    │  │ vecteurs    │  │ vecteurs    │  copies
            │ zone BIOS   │  │ zone BIOS   │  │ zone BIOS   │  échangées
            ├─────────────┴──┴─────────────┴──┴─────────────┤
            │      DOS, pilotes, KEYB, MDV86 (résident)     │  commun
            ├─────────────┬──┬─────────────┬──┬─────────────┤
 ~0B000     │ COMMAND.COM │  │ COMMAND.COM │  │ COMMAND.COM │  pages
            │ programmes  │  │ programmes  │  │ programmes  │  propres
 A0000      ├─────────────┤  ├─────────────┤  ├─────────────┤
            │ écran       │  │ écran       │  │ écran       │  pages
            │             │  │ (tampon)    │  │ (tampon)    │  propres
            ├─────────────┴──┴─────────────┴──┴─────────────┤
 C0000      │                 ROM, BIOS                      │  commun
 100000     │   mémoire haute (DOS=HIGH) et mémoire étendue  │  commun
            └───────────────────────────────────────────────┘
```

La pagination fait le travail : dans la table des pages de chaque console, les
pages de DOS pointent vers la même mémoire physique, celles des programmes
vers une zone propre à la console, prise dans la mémoire étendue.

### 4.2 Le changement de console

Quand l'horloge sonne et qu'il y a plusieurs consoles, le moniteur se demande
s'il peut passer à la suivante. Il ne le fait que si c'est **sûr** :

1. le drapeau d'interruption virtuel de la console est à 1 (elle n'est pas
   dans une section critique) ;
2. DOS n'est pas occupé (InDOS = 0), ou il est au repos dans INT 28h ;
3. DOS ne traite pas une erreur critique (ErrorMode = 0) ;
4. le BIOS vidéo et le BIOS disque ne sont pas en cours d'utilisation (MDV86
   compte les appels en cours à INT 10h et INT 13h) ;
5. aucune interruption matérielle n'est en cours de traitement ;
6. la console n'est pas au milieu d'un appel à HIMEM.

Si toutes les conditions sont remplies, il **sauvegarde** l'état de la console
qui part et **restaure** celui de la console qui arrive :

- ses registres (ils sont déjà sur la pile du moniteur) ;
- la zone échangeable de DOS (SDA) ;
- la table des répertoires courants (CDS) ;
- la table des vecteurs d'interruption ;
- une partie de la zone de données du BIOS : ce qui concerne le clavier (le
  tampon des touches, l'état des touches Maj, Ctrl, Alt) et l'écran (le mode
  vidéo, la position du curseur) ;
- son drapeau d'interruption virtuel et sa ligne A20.

Enfin, il charge la table des pages de la nouvelle console dans le registre
CR3. À l'instant où il rend la main, l'adresse 0B00:0000 désigne la mémoire de
l'autre console : celle-ci reprend son travail exactement là où elle l'avait
laissé.

> **Pourquoi pas toute la zone du BIOS ?** Certaines de ses valeurs décrivent
> la machine réelle et doivent rester communes : le compteur de tics de
> l'horloge (sinon l'heure avancerait à des vitesses différentes selon la
> console), l'état du lecteur de disquettes, celui du disque dur. Le moniteur
> échange quatre morceaux précis et laisse le reste.

### 4.3 Créer une console

Ctrl+Alt+F2 crée une console. Le moniteur lui fabrique un état de départ :

- une copie de la zone échangeable, des répertoires et des vecteurs, prise
  **au moment de l'installation de MDV86** (quand DOS était dans un état
  connu et propre) ;
- une zone de mémoire vide, avec un en-tête DOS (MCB) qui la déclare libre ;
- un écran vide ;
- et un petit programme de démarrage, résident dans MDV86, qui affiche
  « MultiDOS V86 - console 2 », crée un PSP pour la console et lance
  COMMAND.COM.

Quand l'utilisateur tape `EXIT`, COMMAND.COM se termine et rend la main à ce
programme de démarrage, qui prévient le moniteur (fonction 3) : la console est
supprimée.

### 4.4 Ne pas gaspiller le processeur

Une console qui n'a rien à faire (COMMAND.COM qui attend une commande) n'est
pas immobile : DOS tourne en boucle en se demandant « y a-t-il une touche ? »,
en appelant INT 28h à chaque tour. Avec un simple tourniquet, elle reçoit
autant de temps que les consoles qui travaillent : avec deux consoles, une
compilation va deux fois moins vite, juste parce que l'autre console attend.

Le moniteur voit passer chaque `INT 21h` et chaque `INT 28h`. Il peut donc
reconnaître une console **au repos** : elle appelle INT 28h alors que sa
dernière fonction DOS était une lecture du clavier (fonctions 01h, 07h, 08h,
0Ah, 0Ch, 3Fh), ou qu'elle appelle sans cesse « y a-t-il une touche ? »
(fonction 0Bh, deux fois de suite : c'est ce que fait DOSKEY). Une telle console
**cède son tour immédiatement**. Résultat mesuré dans QEMU : dans le même laps
de temps, un compteur en arrière-plan avance environ six fois plus.

Avec une exception importante, apprise à nos dépens (chapitre 6, bug 10) : la
console **au premier plan**, celle où l'on tape, ne cède pas son tour.

### 4.5 Ctrl+C

Un dernier point, plus surprenant qu'il n'y paraît. Quand on appuie sur Ctrl+C,
le caractère 03h arrive dans le tampon du clavier comme n'importe quel autre.
C'est DOS qui, de temps en temps, regarde le tampon et, s'il y trouve un 03h,
interrompt le programme. Mais *de temps en temps* seulement :

- avec `BREAK=OFF` (la valeur par défaut), DOS ne regarde que pendant les
  entrées-sorties de caractères (un affichage, une lecture au clavier) ;
- avec `BREAK=ON`, il regarde à **chaque** appel à `INT 21h`.

Les sources de MS-DOS 4.00 le montrent : la vérification se fait dans une
routine qui interroge le pilote de la console sans retirer le caractère du
tampon. Dans une boucle de copies de fichiers, sans cache disque, DOS peut
passer plusieurs dizaines de secondes sans y passer. Nous l'avons chronométré
dans 86Box : 27 s avec une seule console, une minute avec deux consoles
occupées, et **2 à 3 s** avec `BREAK=ON`. Ce n'est pas un défaut du moniteur,
mais il rend le défaut de DOS beaucoup plus visible.

---

## Chapitre 5. Le clavier, l'écran et la ligne A20

Trois périphériques demandent un traitement particulier, parce qu'ils sont
**uniques** alors que les consoles sont plusieurs. Ce sont aussi ceux qui ont
donné le plus de fil à retordre.

### 5.1 L'écran

La console au premier plan doit voir le vrai écran ; les autres doivent
continuer à « afficher » sans rien abîmer. En mode texte, l'écran est un
tableau de 80 × 25 caractères (avec leur couleur) rangé à l'adresse B8000.
Pour chaque console en arrière-plan, le moniteur fait pointer les pages de
B8000 vers un **tampon** de 32 Ko en mémoire étendue. La console écrit dans
son tampon en croyant écrire à l'écran. Quand on la met au premier plan, le
moniteur recopie le vrai écran dans le tampon de celle qui part, le tampon de
celle qui arrive dans le vrai écran, et échange les correspondances de pages.

Mais l'écran n'est pas seulement une mémoire. La position du curseur
clignotant et l'adresse de début de l'affichage sont des **registres** du
contrôleur vidéo (le CRTC), qu'on programme par les ports 3D4h (le numéro du
registre) et 3D5h (sa valeur). Si une console en arrière-plan déplace son
curseur, elle ne doit pas déplacer celui de l'écran. Le moniteur intercepte
donc ces deux ports : il tient pour chaque console une copie de ses registres
CRTC, transmet les écritures au vrai contrôleur seulement pour la console au
premier plan, et réinstalle les registres d'une console quand elle revient au
premier plan.

### 5.2 Le clavier

Le clavier est le plus délicat. Rappelons comment il marche sur un PC :

1. on appuie sur une touche ; le contrôleur du clavier (un microcontrôleur
   Intel 8042) range son **code de touche** (*scancode*) dans son registre de
   sortie et déclenche l'IRQ 1 ;
2. le gestionnaire de l'interruption 09h (KEYB, puis le BIOS) lit le code au
   port 60h, le traduit en caractère selon la disposition du clavier et l'état
   des touches Maj, Ctrl, Alt, et le range dans le tampon des touches de la
   zone BIOS ;
3. il signale la fin de l'interruption au contrôleur d'interruptions (en
   écrivant 20h au port 20h) ;
4. plus tard, le programme lit le caractère dans le tampon, par `INT 16h`.

Une touche n'est pas un seul code : on reçoit un code quand on l'enfonce, un
autre (le même + 80h) quand on la relâche. Certaines touches envoient un
préfixe E0h : Alt droite, par exemple, envoie `E0 38` puis `E0 B8`. Sur un
clavier Mac AZERTY, l'antislash demande Maj + Option droite + « : », soit
six événements (trois appuis, trois relâchements) et huit octets :
`E0 38 36 34 B4 E0 B8 B6`.

Seule la console au premier plan doit recevoir les touches. Le premier réflexe
est simple : quand l'IRQ 1 arrive et que la console courante n'est pas celle du
premier plan, on la met en attente, et on la livrera quand on aura basculé.
C'est ce que faisait la première version. C'était une erreur, et elle a coûté
cher (chapitre 6, bug 5) : pendant l'attente, l'IRQ 1 reste « en service »
dans le contrôleur d'interruptions, qui **bloque alors toutes les IRQ de
priorité plus basse**, dont l'IRQ 14 du disque dur.

La version actuelle **virtualise** le clavier :

- dès que l'IRQ 1 arrive, le moniteur lit lui-même le code au port 60h, le
  range dans une **file** de 32 octets, et signale tout de suite la fin de
  l'interruption au vrai contrôleur : aucune IRQ ne reste bloquée ;
- il livre les codes un par un à la console au premier plan, sous forme d'une
  IRQ 1 **virtuelle** ;
- quand cette console lit le port 60h, le moniteur lui renvoie le code de la
  file (KEYB puis le BIOS le lisent tous les deux : il faut renvoyer le même) ;
- quand elle signale la fin de l'interruption (port 20h), le moniteur
  l'intercepte : le vrai contrôleur a déjà été prévenu, et l'on passe au code
  suivant ;
- une console en arrière-plan qui lit le port 60h n'obtient rien de neuf : elle
  ne doit pas voler les touches de la console au premier plan (bug 9).

Le moniteur suit aussi lui-même l'état de Ctrl et d'Alt, pour reconnaître
Ctrl+Alt+F1 à F4 (qui changent de console, et ne sont pas transmis) et
Ctrl+Alt+Suppr (qui redémarre la machine : le BIOS ne sait pas le faire depuis
le mode V86, bug 8).

### 5.3 La ligne A20

Reste un vestige de l'histoire du PC, qui a donné lieu à l'un des bugs les plus
retors.

Sur le 8086, l'adresse FFFF:0010 vaut `FFFF0 + 10 = 100000`, qui ne tient pas
sur 20 bits : le 21e bit est perdu et l'adresse « fait le tour » vers 00000.
Certains programmes des années 1980 comptaient sur ce repliement. Quand le 286
est arrivé avec ses 24 bits d'adresse, IBM a ajouté une porte logique sur la
21e ligne d'adresse, **A20**, pilotée par le contrôleur du clavier : fermée,
elle simule le repliement du 8086 ; ouverte, elle donne accès aux 64 Ko situés
juste au-dessus de 1 Mo, la **mémoire haute** (HMA). Avec `DOS=HIGH`, c'est là
que MS-DOS range une grande partie de son code.

DOS ouvre et ferme la ligne A20 en permanence : il la ferme quand il lance un
programme (pour les vieux programmes qui comptent sur le repliement) et la
rouvre à chaque appel `INT 21h` (pour exécuter son propre code, en mémoire
haute). Il passe pour cela par HIMEM, fonctions XMS 03h à 07h.

Dans le moniteur, la ligne A20 réelle reste toujours ouverte, et chaque console
a une A20 **virtuelle** : quand elle est « fermée », les pages de la mémoire
haute de la console pointent vers les 64 Ko du bas, ce qui reproduit le
repliement. Le moniteur intercepte les ports par lesquels HIMEM pilote la
ligne (60h et 64h pour le contrôleur du clavier, 92h pour la porte rapide).

Le piège : HIMEM est **commun** à toutes les consoles, et il retient dans ses
propres variables si la ligne est ouverte et combien de fois on l'a demandée.
Quand une console ferme sa ligne et qu'une autre demande à ouvrir la sienne,
HIMEM répond « déjà ouverte » sans toucher au matériel ; la seconde console
entre dans le code de DOS en mémoire haute... avec une ligne fermée, et exécute
n'importe quoi (bug 4).

La solution consiste à **détourner HIMEM**. La norme XMS l'avait prévu : le
point d'entrée de HIMEM commence par un saut court (`EB 03`) suivi de trois
`NOP`, précisément pour qu'un autre programme puisse le remplacer par un saut
long vers son propre code. MDV86 suit la chaîne des détournements déjà posés
(sur notre machine de test, un autre programme l'avait déjà fait) jusqu'au saut
court de HIMEM, et le remplace. Désormais, les fonctions 03h à 07h sont traitées
par le moniteur, **console par console**, avec un compteur par console ; les
autres fonctions vont à HIMEM comme avant.

---

## Chapitre 6. Journal de bord : dix bugs et ce qu'ils enseignent

Un moniteur ne se débogue pas comme un programme ordinaire : quand il se
trompe, la machine se fige, redémarre, ou affiche n'importe quoi, sans message.
Voici, dans l'ordre où ils sont apparus, dix bugs de MultiDOS. Chacun a une
cause précise, souvent inattendue, et une leçon qui dépasse MultiDOS.

### Bug 1 : le moniteur qui plantait en revenant dans DOS

**Symptôme.** Au premier essai, MDV86 plante à l'instant même où il doit
rendre la main à DOS en mode V86, avec une exception 0Ah (« TSS invalide »).

**Cause.** Le registre des indicateurs contient un bit NT (*Nested Task*),
hérité de DOS au moment où le chargeur passe en mode protégé. Quand il vaut 1,
l'instruction `IRETD` ne fait pas un retour d'interruption, mais un **retour
de tâche**, vers une tâche « parente » qui n'existe pas.

**Correction.** Mettre les indicateurs à une valeur connue (`push 2 / popfd`)
avant toute chose.

**Leçon.** En programmation système, **aucun état hérité n'est neutre**.
Initialiser explicitement tout ce que le processeur peut lire.

### Bug 2 : la console 2 qui écrivait n'importe où

**Symptôme.** À la création de la deuxième console, l'écran se remplit de
caractères étranges : on reconnaît des morceaux du disque.

**Cause.** Le tableau des consoles avait des éléments de 136 octets, et le
code calculait l'adresse de la console *n* par `imul ebx, ecx, 136`. MASM 6.00
a codé la constante 136 sur un seul octet **signé**, où elle vaut... −120.
L'adresse de la console 2 était donc calculée au-dessous de celle de la
console 1, au milieu d'autres données.

**Correction.** Des éléments de 256 octets (et la vérification, dans le
listing, que l'instruction est bien codée).

**Leçon.** Quand un bug semble impossible, **lire le code machine** produit.
L'assembleur aussi peut se tromper.

### Bug 3 : la console 1 qui ne revenait pas

**Symptôme.** Ctrl+Alt+F2 crée bien la console 2. Ctrl+Alt+F1 réaffiche
l'écran de la console 1... puis plus rien ne répond.

**Cause.** Le moniteur attendait un moment sûr pour revenir à la console 1.
Or la console 2, au repos dans COMMAND.COM, était dans INT 28h, et l'instruction
`INT` venait de mettre son drapeau d'interruption virtuel à 0. La condition
« drapeau à 1 » n'était jamais remplie au moment où il fallait.

**Correction.** L'entrée dans INT 28h est en elle-même un moment sûr.

**Leçon.** Les conditions de sécurité doivent être pensées **au moment exact**
où on les teste, pas en général.

### Bug 4 : le code de DOS remplacé par des zéros

**Symptôme.** Deux consoles qui copient des fichiers en même temps : au bout
de quelques secondes, l'une se fige. Le moniteur montre qu'elle exécute en
boucle une instruction invalide, en FDC8:86C5, dans le code de DOS en mémoire
haute.

**Cause.** La ligne A20 virtuelle de la console était fermée : à cette
adresse, elle ne voyait pas le code de DOS, mais la mémoire basse. Le
chapitre 5 explique comment on en arrive là : l'état de HIMEM, commun aux
consoles, ne correspondait plus à celui de chaque console. Ce bug a été
corrigé deux fois : d'abord en rendant l'A20 commune à toutes les consoles (ce
qui a déplacé le problème : une console fermait la ligne pendant qu'une autre
exécutait DOS, d'où une erreur fatale dans 86Box), puis correctement, en
détournant HIMEM.

**Leçon.** Un état **partagé** (HIMEM) qui décrit une ressource **propre à
chaque console** (sa ligne A20) est une bombe. Il faut soit tout partager, soit
tout séparer.

### Bug 5 : le disque qui ne répondait plus quand on tapait

**Symptôme.** Dans QEMU, tout marche. Dans 86Box, une boucle de copies dans la
console 1, puis Ctrl+Alt+F2 : la machine se fige. Même Ctrl+Alt+Suppr est sans
effet.

**Cause.** Le BIOS de QEMU lit le disque en interrogeant le contrôleur en
boucle ; celui de la carte mère émulée par 86Box (un BIOS Award de 1994) attend
**l'IRQ 14**. Quand on tapait une touche pour la console 2 pendant que la
console 1 attendait son disque, l'IRQ 1 était mise en attente (la console 1
n'était pas au premier plan), donc laissée « en service » dans le contrôleur
d'interruptions. Or le 8259 n'envoie pas une IRQ de priorité inférieure tant
qu'une IRQ de priorité supérieure est en service, et l'IRQ 14 passe après l'IRQ
1. La console 1 attendait son disque indéfiniment, avec le BIOS disque
« occupé », donc sans moment sûr pour basculer vers la console 2 : un
**interblocage**.

**Correction.** Le clavier virtualisé (chapitre 5) : on acquitte l'IRQ 1
aussitôt et l'on garde les codes dans une file.

**Leçon.** Ne jamais garder une ressource matérielle « en suspens » en
attendant une condition logicielle. Et **tester sur plusieurs machines** : ce
bug était invisible sur la première.

### Bug 6 : le curseur figé une ligne au-dessus

**Symptôme.** Sur la machine de l'utilisateur, le curseur reste une ligne
au-dessus de l'invite et ne bouge plus ; dans une nouvelle console, il reste
en haut de l'écran. Dans QEMU, il est à sa place.

**Cause.** Pour déplacer le curseur, le BIOS vidéo de QEMU écrit le numéro du
registre (port 3D4h) puis sa valeur (port 3D5h), en deux instructions. Celui de
la carte vidéo de 86Box le fait en **une seule** instruction de 16 bits (`out
dx, ax`), qui envoie les deux octets d'un coup. Le moniteur savait traiter ce
cas, mais une sous-routine écrasait le registre qui en indiquait la taille : il
transmettait le numéro du registre et perdait la valeur.

**Correction.** Préserver ce registre.

**Leçon.** Le même matériel standard (un contrôleur VGA) est programmé
**différemment** par des BIOS différents. Un émulateur unique ne suffit pas.

### Bug 7 : Ctrl et Alt restés enfoncés

**Symptôme.** Après Ctrl+Alt+F2, la nouvelle console n'affiche pas les lettres
tapées ; après un `EXIT`, la console 1 non plus.

**Cause.** Le raccourci est reconnu à l'instant où arrive le code de F2 :
la console de départ a vu Ctrl et Alt s'enfoncer, mais c'est la console
d'arrivée qui voit leur relâchement. Pour l'une, Ctrl et Alt restent enfoncés
pour toujours ; chaque lettre devient Ctrl+Alt+lettre, qui ne produit rien.

**Correction.** Le moniteur relâche Ctrl et Alt dans les deux consoles au
moment du changement, et suit lui-même l'état de ces touches.

**Leçon.** Une touche n'est pas un événement mais **deux** (appui et
relâchement). Quiconque découpe un flux d'événements doit veiller à ne pas
couper une paire.

### Bug 8 : Ctrl+Alt+Suppr qui plantait

**Symptôme.** Ctrl+Alt+Suppr affiche les deux lignes rouges : exception 0Dh
en F000:D65A, octets `0F 20 C0`.

**Cause.** `0F 20 C0` est `mov eax, cr0`. Pour redémarrer, le BIOS de la carte
regarde d'abord si le processeur est en mode protégé, en lisant le registre
CR0. En mode V86, cette instruction est interdite.

**Correction.** Le moniteur reconnaît lui-même Ctrl+Alt+Suppr et redémarre la
machine (par le contrôleur du clavier, puis la porte 92h, puis, en dernier
recours, une « triple faute »).

**Leçon.** Les deux lignes rouges, avec les **octets de l'instruction**, ont
suffi à diagnostiquer ce bug sans autre outil. Un bon message d'erreur fatale
vaut plusieurs heures de débogage.

### Bug 9 : la console en arrière-plan qui volait les touches

**Symptôme.** Des touches disparaissent de temps en temps, surtout les
combinaisons avec Option droite.

**Cause supposée.** En relisant le code du clavier virtuel, on a trouvé une
faille : une console en arrière-plan qui lisait le port 60h en dehors de toute
interruption (certains programmes interrogent le clavier en boucle) aurait reçu
le code suivant de la file, ou celui du vrai contrôleur, et l'aurait **retiré**
à la console au premier plan.

**Correction.** Une console en arrière-plan ne prend plus rien au clavier.

**Mais.** Les touches continuaient à disparaître : la faille était réelle, mais
ce n'était pas elle. C'est le bug suivant.

**Leçon.** Corriger une faille plausible n'est pas corriger le bug : il faut
**revérifier le symptôme** après chaque correction.

### Bug 10 : l'antislash qui bloquait la saisie

**Symptôme.** Dans une console sans DOSKEY, `\`, `|`, `[` et `]` se perdent,
ou deviennent `¢` ; parfois la saisie semble bloquée jusqu'à ce qu'on change
de console. Dans le programme KEYS, qui lit le clavier directement, tout est
parfait.

**Enquête.** Les codes reçus sont justes et dans le bon ordre (KEYS le montre).
La console au premier plan ne lit jamais le port 60h en dehors de ses
interruptions (un compteur ajouté pour l'occasion le prouve).
En désactivant une à une les nouveautés de la version précédente, on trouve le
coupable : le « repos » de la section 4.4. La console au premier plan, en
attente dans DOS, cédait son tour à chaque INT 28h, **entre deux codes d'une
même combinaison**. Quelque part dans la chaîne KEYB, BIOS, DOS, un état n'est
pas conservé d'un passage à l'autre, et la combinaison est mal interprétée.

**Correction.** Seules les consoles en arrière-plan cèdent leur tour. Testé :
dix-huit lignes de caractères spéciaux sans une erreur, y compris pendant
qu'une boucle de copies tourne dans une autre console.

**Leçon.** Cette fois, on ne connaît pas la cause profonde ; on connaît le
**déclencheur**, et l'on sait le supprimer. Dans un système aussi ancien et
aussi peu documenté que DOS, c'est parfois le mieux qu'on puisse faire. La
méthode (isoler, mesurer, retirer une variable à la fois) a été plus utile que
n'importe quelle théorie.

---

## Chapitre 7. La méthode : tester un système qu'on ne voit pas

### 7.1 Deux émulateurs valent mieux qu'un

MultiDOS a été développé dans **QEMU**, un émulateur qu'on peut piloter par
programme : envoyer des touches, lire la mémoire de l'écran, lire n'importe
quelle adresse de la mémoire pendant que la machine tourne. Un petit harnais en
Python démarre la machine virtuelle, tape des commandes (en tenant compte de la
disposition AZERTY Mac), lit l'écran et vérifie le résultat. Chaque test dure
une minute ; on peut en lancer des dizaines.

Mais les bugs 5, 6, 8 et 10 étaient **invisibles dans QEMU**. Ils dépendaient
du BIOS de la carte mère, du BIOS de la carte vidéo, de la façon dont le
contrôleur du clavier enchaîne les codes. Ils ont été trouvés sur la machine de
l'utilisateur, sous **86Box**, un émulateur qui reproduit fidèlement des cartes
mères réelles avec leurs BIOS d'origine. La solution a été de compiler 86Box
dans l'environnement de développement, avec la même carte mère (A-Trend
ATC-1762, BIOS Award 4.50G, 486DX2-66, 8 Mo) et une copie du disque de
l'utilisateur, piloté par un serveur X virtuel et un outil qui simule le
clavier.

Ce montage a lui-même réservé une surprise : Ctrl+Alt+F2, tapé dans le serveur
X virtuel, n'arrivait jamais à 86Box. Le serveur X l'interprétait comme « passer
à la console virtuelle 2 » de Linux. Il a fallu désactiver ce raccourci du
serveur X. Ironie : un raccourci de changement de console qui en avalait un
autre.

### 7.2 Une ligne d'état

Dans 86Box, on ne peut pas lire la mémoire de l'extérieur. On a donc compilé une
version spéciale de MDV86 qui écrit, à chaque tic de l'horloge, une **ligne
d'état** en bas de l'écran réel : console courante et au premier plan, drapeau
d'interruption virtuel, InDOS, IRQ en attente, adresse où se trouve la console,
registres du contrôleur d'interruptions, état de la file du clavier. Une
capture d'écran donne alors un instantané complet de l'état du moniteur. C'est
cette ligne qui a révélé, par exemple, que Ctrl+Alt+F2 n'atteignait pas la
machine (le code de F2 n'apparaissait jamais), ou qu'une console au repos
gardait presque tout le processeur.

### 7.3 Des outils de test côté utilisateur

L'utilisateur, lui, teste sur sa machine, avec son clavier, son Mac, son
logiciel de remappage du clavier. Pour que ses essais soient exploitables, on
lui fournit :

- **KEYS**, qui affiche chaque code reçu du clavier et le caractère obtenu. Il
  a montré que le clavier envoyait bien les bons codes pour l'antislash, et
  donc que le problème était plus loin dans la chaîne ;
- **MDTEST**, qui lance une série de tests (moniteur, mémoire, ligne A20,
  vitesse, clavier par DOS, Ctrl+C) et écrit les résultats dans un fichier
  texte, `C:\MDTEST.LOG`, que l'on peut lancer dans plusieurs consoles à la fois
  et renvoyer tel quel ;
- **TESTS.md**, une liste de vérifications à refaire à chaque version.

Une vidéo montre ce que l'utilisateur voit ; un journal montre ce que la
machine sait. Les deux se complètent.

### 7.4 Ce qui reste à faire

Le moniteur actuel est le jalon V2 d'un plan qui en compte sept :

| Jalon | Contenu |
|---|---|
| V1 | un seul DOS sous moniteur |
| V2 | plusieurs consoles simultanées |
| V3 | clavier et raccourcis (largement fait) |
| V4 | DOS partagé proprement : erreurs critiques par console, Ctrl+Break, partage de fichiers |
| V5 | mémoire EMS émulée |
| V6 | mémoire supérieure (UMB) |
| V7 | fusion, nettoyage |

Le V5 et le V6 reprendront le rôle d'EMM386, ce qui permettra de se passer du
menu de démarrage. Le V4 est le plus délicat : deux consoles qui ouvrent le
même fichier, une erreur de disquette dans une console en arrière-plan, autant
de situations où DOS, conçu pour un seul programme, n'a jamais prévu de
réponse.

---

## Annexe A. Aide-mémoire

### Adresses et ports

| Adresse | Contenu |
|---|---|
| 0000:0000 | table des vecteurs d'interruption (256 × 4 octets) |
| 0040:0017 | état des touches (Maj droite 01, Maj gauche 02, Ctrl 04, Alt 08, verrouillages 10-40, Inser 80) |
| 0040:001A, 001C | tête et queue du tampon des touches |
| 0040:006C | compteur de tics (18,2 par seconde) |
| 0040:0072 | 1234h : redémarrage à chaud |
| 0040:0096 | état étendu (préfixe E0, Ctrl et Alt droits) |
| B800:0000 | écran en mode texte couleur |
| FFFF:0010 | début de la mémoire haute (HMA) |

| Port | Rôle |
|---|---|
| 20h, 21h | PIC maître (fin d'interruption : 20h ; masque) |
| A0h, A1h | PIC esclave |
| 40h-43h | horloge (8253/8254) |
| 60h | données du clavier |
| 64h | état et commandes du contrôleur du clavier (bit 0 : donnée prête) |
| 92h | porte A20 rapide (bit 1), redémarrage (bit 0) |
| 3D4h, 3D5h | contrôleur vidéo : index, valeur (curseur : 0Eh, 0Fh) |

### Fonctions DOS utiles à un moniteur

| Appel | Rôle |
|---|---|
| INT 21h, 34h | adresse de l'indicateur InDOS |
| INT 21h, 5D06h | adresse et tailles de la zone échangeable (SDA) |
| INT 21h, 50h, 51h | changer, lire le PSP courant |
| INT 21h, 55h | créer un PSP |
| INT 21h, 4B00h | lancer un programme |
| INT 28h | DOS au repos |
| INT 2Fh, 4300h, 4310h | HIMEM présent ? point d'entrée XMS |
| INT 15h, 87h | copie de mémoire étendue (par le BIOS) |

### Instructions sensibles en mode V86 (IOPL = 0)

`CLI`, `STI`, `PUSHF`, `POPF`, `INT n`, `INTO`, `IRET`, `HLT` → #GP.
`IN`, `OUT`, `INS`, `OUTS` → selon la table de permission des ports.
`MOV CRn`, `LGDT`, `LIDT`, `LMSW`... → #GP (interdites).

---

## Annexe B. Pour aller plus loin

- **Intel, *80386 Programmer's Reference Manual*** (1986), chapitre 15
  « Virtual-8086 Mode » : la référence, courte et claire.
- **Ralf Brown, *Interrupt List*** : la liste de toutes les interruptions du
  PC, documentées ou non (InDOS, SDA, XMS, BIOS...). Indispensable.
- **Les sources de MS-DOS 4.00**, publiées par Microsoft sous licence MIT
  (dépôt `microsoft/MS-DOS` sur GitHub) : pour voir comment DOS vérifie Ctrl+C,
  quand il appelle INT 28h, ce que contient la zone échangeable.
- **La spécification XMS 3.0** : le saut court au début du point d'entrée, et
  la façon de le détourner.
- **Andrew Schulman et al., *Undocumented DOS*** : la référence sur la zone
  échangeable, InDOS et les techniques des TSR et des logiciels multitâches.
- **Le code de MultiDOS** (`v86/mdv86.asm`) : environ 4 000 lignes
  d'assembleur, commentées, qui mettent en pratique tout ce qui précède.
