@echo off
setlocal EnableExtensions DisableDelayedExpansion
chcp 65001 >nul
rem ============================================================================
rem  envoyer-sur-la-vm.bat : copier un ou plusieurs fichiers du PC vers la VM SAGE
rem  (dans le dossier personnel du compte, ~/), avec une clé SSH ou un mot de passe.
rem
rem  Utilisation : glisser le ou les fichiers sur ce .bat, ou double-cliquer dessus
rem  puis glisser les fichiers dans la fenêtre. Rien n'est installé ni modifié sur
rem  le PC, à part un petit fichier qui retient l'adresse de la VM et le chemin de
rem  la clé (jamais un mot de passe) : %USERPROFILE%\.sage-envoi.txt
rem ============================================================================
title Envoyer des fichiers sur la VM SAGE
set "MEMO=%USERPROFILE%\.sage-envoi.txt"
set "VM="
set "CLE="
if exist "%MEMO%" for /f "usebackq tokens=1,* delims==" %%a in ("%MEMO%") do (
  if /i "%%a"=="VM" set "VM=%%b"
  if /i "%%a"=="CLE" set "CLE=%%b"
)

echo.
echo  Envoyer des fichiers sur la VM SAGE
echo  ===================================
echo.

rem --- 1. Le client SSH de Windows (scp, ssh) est-il là ?
where scp >nul 2>&1
if errorlevel 1 (
  echo  [ERREUR] La commande scp est introuvable sur ce PC.
  echo           Ajouter le client OpenSSH de Windows : Paramètres ^> Applications ^>
  echo           Fonctionnalités facultatives ^> Ajouter une fonctionnalité ^> « Client OpenSSH ».
  goto :fin_erreur
)

rem --- 2. Les fichiers à envoyer
set "FICHIERS="
set "NB=0"
if "%~1"=="" goto :demander_fichiers
:boucle_args
if "%~1"=="" goto :fichiers_ok
call :ajouter_fichier "%~f1"
if errorlevel 1 goto :fin_erreur
shift
goto :boucle_args

:demander_fichiers
echo  Glisser ici le fichier à envoyer (ex. sage.zip), puis Entrée.
echo  Pour plusieurs fichiers : les glisser l'un après l'autre, Entrée sur une ligne vide pour finir.
:encore_un
set "F="
set /p "F=  Fichier : "
if not defined F goto :fichiers_ok
set "F=%F:"=%"
call :ajouter_fichier "%F%"
if errorlevel 1 goto :fin_erreur
goto :encore_un

:fichiers_ok
if "%NB%"=="0" (
  echo  [ERREUR] Aucun fichier donné.
  goto :fin_erreur
)

rem --- 3. La VM et la manière de se connecter
echo.
if defined VM (
  echo  VM : %VM%   ^(Entrée pour garder, ou taper une autre adresse^)
) else (
  echo  Adresse de la VM, sous la forme compte@adresse ^(ex. adminsage@203.0.113.10^)
  echo  — à demander à celui qui a créé la VM.
)
set "NOUVELLE="
set /p "NOUVELLE=  VM : "
if not defined NOUVELLE goto :vm_lue
set "NOUVELLE=%NOUVELLE:"=%"
set "VM=%NOUVELLE: =%"
:vm_lue
if not defined VM (
  echo  [ERREUR] Aucune adresse de VM.
  goto :fin_erreur
)
echo %VM%| findstr /r "^[^@][^@]*@[^@][^@]*$" >nul
if errorlevel 1 (
  echo  [ERREUR] « %VM% » n'est pas de la forme compte@adresse ^(ex. adminsage@203.0.113.10^).
  goto :fin_erreur
)

echo.
if defined CLE (
  echo  Clé SSH : %CLE%
  echo  ^(Entrée pour garder ; taper « aucune » pour se connecter par mot de passe ; ou glisser une autre clé^)
) else (
  echo  Clé SSH : glisser ici le fichier de la clé privée, ou Entrée s'il n'y a pas de clé ^(mot de passe^).
)
set "NOUVELLE="
set /p "NOUVELLE=  Clé : "
if not defined NOUVELLE goto :cle_lue
set "NOUVELLE=%NOUVELLE:"=%"
if /i "%NOUVELLE%"=="aucune" (set "CLE=") else (set "CLE=%NOUVELLE%")
:cle_lue
if not defined CLE goto :cle_ok
if not exist "%CLE%" (
  echo  [ERREUR] La clé « %CLE% » est introuvable sur ce PC.
  goto :fin_erreur
)
rem scp perd les \ du chemin de la clé : on écrit le chemin avec des /
set "CLE=%CLE:\=/%"
:cle_ok

rem Retenir la VM et le chemin de la clé pour la prochaine fois (jamais de mot de passe)
> "%MEMO%" echo VM=%VM%
>> "%MEMO%" echo CLE=%CLE%

rem --- 4. Envoi
echo.
echo  Envoi de %NB% fichier(s) vers %VM%, dans ~/ ...
if defined CLE (
  echo  ^(si la clé a une phrase secrète, elle est demandée^)
  scp -i "%CLE%" %FICHIERS% "%VM%:~/"
) else (
  echo  Le mot de passe de la VM est demandé : rien ne s'affiche pendant la frappe, c'est normal.
  scp %FICHIERS% "%VM%:~/"
)
if errorlevel 1 goto :echec_envoi

echo.
echo  [OK] Fichier(s) envoyé(s) dans le dossier personnel de %VM% ^(~/^).
echo       Sur la VM, « ls -l ~ » les montre. Suite : le Tutoriel, à l'étape où vous étiez.
echo.
pause
exit /b 0

:echec_envoi
echo.
echo  [ERREUR] L'envoi n'a pas abouti. Selon le message juste au-dessus :
echo   - « Permission denied (publickey) » : avec une clé, phrase secrète mal saisie ;
echo     sans clé, la VM n'accepte pas les mots de passe : demander une clé à celui qui l'a créée.
echo   - « Permission denied, please try again » : mot de passe incorrect.
echo   - « Connection timed out » ou « Connection refused » : adresse fausse, VM éteinte, ou port 22
echo     fermé pour ce PC ^(pare-feu Azure^) : vérifier avec celui qui a créé la VM.
echo   - « Host key verification failed » : la VM a été recréée avec la même adresse ;
echo     taper dans une fenêtre : ssh-keygen -R ^<adresse^>   puis relancer.
echo   - Une question « Are you sure you want to continue connecting » : répondre yes.
goto :fin_erreur

:fin_erreur
echo.
pause
exit /b 1

rem --- ajouter_fichier "<chemin>" : vérifie qu'il existe et que ce n'est pas un dossier
:ajouter_fichier
if not exist "%~1" (
  echo  [ERREUR] Fichier introuvable : %~1
  exit /b 1
)
if exist "%~1\*" (
  echo  [ERREUR] « %~1 » est un dossier : donner le fichier lui-même ^(ex. sage.zip^).
  exit /b 1
)
set FICHIERS=%FICHIERS% "%~f1"
set /a NB+=1
echo  - %~nx1  ^(%~z1 octets^)
exit /b 0
