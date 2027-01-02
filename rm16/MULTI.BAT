@echo off
REM Execute au demarrage de chaque console 2 a 4 (MULTIDOS -> COMMAND /K).
REM %1 = numero de la console : on l'expose dans la variable CONSOLE.
REM Charger les TSR SANS LH : en memoire conventionnelle, ils disparaissent
REM avec la console et ne fuient pas en memoire superieure.
SET CONSOLE=%1
REM PROMPT=[Console %CONSOLE%]$P$G   (decommenter pour l'afficher au prompt)
DOSKEY
TABKEY > NUL
VER
