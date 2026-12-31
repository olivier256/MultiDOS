# MultiDOS : fiche de reprise

*État au 31 décembre 2026. À relire avant de reprendre le travail, et à
coller (avec le bloc de la fin) au début d'un nouveau chat.*

## 1. Le projet en deux phrases

MultiDOS fait tourner plusieurs consoles MS-DOS 6.22 **en même temps** sur un
486 : Ctrl+Alt+F1..F4 change de console, et chaque console croit être seule
sur la machine. Deux pistes : `rm16/` (mode réel, une console active à la
fois, terminée en v0.3) et `v86/` (moniteur 386 en mode V86, le vrai projet).

## 2. Où on en est

**Branche `v86`, MDV86 version 0.7, jalon V2 (consoles simultanées).**

Ce qui marche, testé dans QEMU et dans 86Box (A-Trend ATC-1762, BIOS Award
4.50G, 486DX2-66, 8 Mo, ET4000, la machine de test d'Olivier) :

- DOS complet sous le moniteur : DOSKEY, KEYB FR, DISPLAY, RAMDRIVE /E,
  SMARTDRV, MEM, CHKDSK, EDIT, ML et LINK.
- Jusqu'à 4 consoles simultanées, environ 590 Ko libres chacune ; le
  processeur est partagé (vitesse divisée par deux avec deux consoles actives).
- Disque partagé sans corruption : boucles de copies + FC dans plusieurs
  consoles, CHKDSK propre ensuite.
- Écran et curseur propres à chaque console ; `MDV86 /N /F /S`, `EXIT`.
- Ctrl+C rapide avec `BREAK=ON` (moins de 5 s).
- Ctrl+Alt+Suppr redémarre (fait par le moniteur).
- Caractères spéciaux du clavier Mac (`\ | [ ]` par Maj + Option droite)
  justes dans KEYS, même pendant qu'une autre console travaille (depuis 0.7).

## 3. Ce qui bloque

**Le clavier de la console au premier plan se dérègle quand une autre console
travaille** (COUNT en console 1, saisie en console 2). Seulement chez Olivier
(86Box sur Mac, Karabiner-Elements, frappe humaine) ; jamais reproduit dans le
86Box de l'environnement de développement (frappe simulée par xdotool).

Symptômes observés avec la 0.7 (captures du 31/12, 20 h 30) :

- KEYS reçoit bien tous les octets (son gestionnaire INT 9 les voit), mais
  au bout d'un moment KEYB **ne produit plus aucun caractère** : Échap
  (`01 / 81`) répété sans effet, Entrée sans effet dans MDTEST.
- L'état 0040:0017 indique **Maj droite enfoncée** (`21`) alors qu'elle a été
  relâchée (`B6` visible) ; la saisie suivante sort en majuscules.
- Un passage par une autre console (Ctrl+Alt+F3 puis F2) **débloque tout**.
  Le changement de console remet donc à zéro l'état fautif : à chercher parmi
  ce que fait `hotkey` / `set_fg` / `load_vm` (Ctrl et Alt relâchés dans la
  zone BIOS, échange des zones BIOS 17h-3Dh et 96h-97h, `kb_busy`, `v_isr1`).

Historique des corrections du clavier, chacune réelle mais pas suffisante :

| Version | Correction |
|---|---|
| 0.3 | clavier virtualisé : IRQ 1 acquittée tout de suite, file de 32 octets, IRQ 1 virtuelle (sinon l'IRQ 14 du disque était bloquée) |
| 0.4 | Ctrl et Alt suivis par le moniteur ; verrouillages communs ; console au repos qui cède son tour |
| 0.5 | la console **au premier plan** ne cède plus son tour à INT 28h ; une console en arrière-plan ne lit plus le clavier |
| 0.6 | une relecture du port 60h après la fin d'interruption renvoie le même octet (plus d'octet avalé) |
| 0.7 | pas de changement de console tant que le gestionnaire du clavier n'a pas fait son IRET (KEYB remet l'indicateur E0 à zéro après sa fin d'interruption) |

Hypothèses encore ouvertes : l'indicateur E0 (0040:0096 bit 1) ou un
indicateur interne de KEYB (KEYB est commun à toutes les consoles) laissé dans
un mauvais état ; une interaction avec le timeout de `kb_busy` (9 tics) ; un
octet E0 ou une relâche perdue au moment d'une bascule.

## 4. Ce qu'on attend pour repartir

**Ne plus corriger à l'aveugle.** La prochaine étape est une mesure :

1. Construire la version de diagnostic : assembler `v86/mdv86.asm` avec
   `DEBUGLINE equ 1` ajouté en première ligne (le code de la ligne d'état est
   déjà dans le source, entre `IFDEF DEBUGLINE` et `ENDIF`). Elle affiche à
   chaque tic, en bas de l'écran réel, en rouge : console courante et au premier
   plan, IF virtuel, InDOS, IRQ en attente, CS:IP, registres des PIC, état de la
   file du clavier (`kmods`, `v_isr1`, tête et queue), 0040:0017.
2. Y ajouter `kb_busy`, `kb_ticks`, `kb_valid`, `obf_shown` et 0040:0096.
3. Olivier refait : COUNT en console 1, KEYS en console 2, tape jusqu'au
   blocage, et **photographie la ligne d'état au moment du blocage**, puis
   après le déblocage par la console 3.
4. Comparer : la valeur qui change entre « bloqué » et « débloqué » désigne
   le coupable.

Après le clavier, le plan reste : V4 (DOS partagé proprement : INT 24h par
console, Ctrl+Break, fichiers ouverts depuis plusieurs consoles), V5 (EMS),
V6 (mémoire supérieure), V7 (fusion, suppression de `rm16/`). **Tant que V5 et
V6 ne sont pas faits, MultiDOS ne remplace pas EMM386** : CODE.EXE avec un gros
fichier (le journal de 550 Ko) a besoin du choix NORMAL du menu.

## 5. Comment travailler

- **Source unique** : `v86/mdv86.asm` (MASM 6.00, environ 4 000 lignes). Il
  contient tout, y compris les 256 petits gestionnaires d'interruption.
- **Compilation** : `v86/BUILD.BAT` (ML puis LINK 5.13). Sur le choix NORMAL du
  menu : sans EMM386, LINK se bloque pour lier MDV86.OBJ.
- **Tests** : `v86/tests/TESTS.md` ; programmes `MDTEST` (journal dans
  `C:\MDTEST.LOG`), `KEYS`, `COUNT`, `MEMFREE`, `READLN`, `ISV86`, `LOOP`,
  `LOOP2`.
- **Configuration** : `v86/config/CONFIG.SYS` et `AUTOEXEC.BAT` (menu NORMAL /
  MULTIDOS ; `BREAK=ON` et MDV86 avant DOSKEY dans MULTIDOS).
- **Documentation** : `v86/README.md` (état, fonctionnement, limites) et
  `docs/superviseurs-dos.md` (le livret : principes et dix bugs racontés).
- **Pièges connus** :
  - copier un fichier dans l'image de disque pendant que 86Box tourne donne un
    fichier de la bonne taille mais au contenu faux : arrêter la VM (ou
    éjecter la disquette) avant ;
  - Ctrl+Alt+Suppr et la fermeture de la VM font planter 86Box sur le Mac,
    même sans MultiDOS ;
  - le profil Karabiner « Default » inverse `<>` et `@#` ; utiliser le profil
    MS-DOS avec FRMACN.SYS ;
  - MASM 6.00 code mal `imul reg, reg, imm` quand la constante est entre 128 et
    255 (d'où `V_SIZE = 256`).
- **Règles du projet** : pas de sources de MS-DOS 6.22 (fuites) ; MS-DOS 4.00
  (MIT) et FreeDOS sont utilisables. C'est Olivier qui commite.

## 6. À coller au début d'un nouveau chat

```
Je reprends le projet MultiDOS (repo GitHub olivier256/MultiDOS, branche v86,
dossier local ~/dev/MultiDOS). Lis d'abord REPRISE.md à la racine, puis
v86/README.md. MDV86 est en version 0.7 (jalon V2, consoles simultanées) ; ce
qui bloque est le clavier qui se dérègle en console 2 quand une autre console
travaille (section 3 de REPRISE.md). On repart de la section 4 : construire la
version de diagnostic (DEBUGLINE) pour mesurer avant de corriger. Ma machine de
test est une VM 86Box (A-Trend ATC-1762, 486DX2-66, 8 Mo) sur Mac, avec MS-DOS
6.22, MASM 6.00, LINK 5.13 et Karabiner-Elements.
```
