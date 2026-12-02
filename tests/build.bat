@echo off
rem Build and run every smoke suite in this directory.
rem
rem   build.bat        builds every suite, runs all but the slow spec coverage ones
rem   build.bat full   builds and runs everything (about 9 minutes more)
rem
rem Any other argument is an error: a mistyped `ful` would run the quick set
rem and print `all suites passed`. Every suite is compiled in both modes, so
rem a slow suite that no longer compiles fails the quick build too.
rem
rem WHY THIS EXISTS. The suites were built by hand, with flags reconstructed
rem from memory each time -- and three of them (UnitListSmoke, NavHistorySmoke,
rem DemoSettingsSmoke) link units from ..\demo through relative `in` paths, so
rem they only compile with the CURRENT DIRECTORY set here. Getting that wrong
rem produces "F1026 File not found: '..\demo\...'", which reads like a missing
rem file rather than a wrong cwd. Both facts now live in one place.
rem
rem WIN32, deliberately: these are unit suites over fixtures, not corpus runs.
rem The Win64 rule (see demo\build.bat and the README) is about analyzing a real
rem project's closure, which none of these do.
rem
rem DCUS go to ..\out\dcu\win32 -- the repository's one throwaway directory,
rem shared by every build here, split by platform because the same units also
rem compile for Win64 (tools\, demo\) and PasTree.Types.dcu would otherwise
rem exist twice under one name. Nothing reads a .dcu between runs (every call
rem below passes -B), so that directory exists to be deleted: one path to skip
rem in a backup, one path to clear when a build looks stale.
rem
rem CHECKED BUILDS: -$Q+ (integer overflow) and -$R+ (range). Not a style
rem preference - this library is compiled by whatever project links it, and RAD
rem Studio's stock Debug configuration sets both. Whatever the suites do not
rem exercise with them ON is a behaviour half the hosts get and nothing here
rem tests. Note that -Q, right beside them, is the compiler's QUIET switch and
rem has nothing to do with overflow; the two read alike and that cost a
rem misreading once already (the comment in PasTree.CondEval claiming these
rem suites were checked builds, when they were not).
rem
rem Turned on after 0.15.1, where three FNV hashes raised EIntOverflow under a
rem host's $Q+ because wraparound IS their algorithm. That reached a user as an
rem access violation with no visible cause, in a server built from the IDE
rem rather than by its own script, and took two rounds to find. These flags
rem would have caught it here, in the repository that owns the defect.
setlocal enabledelayedexpansion
call "C:\Program Files (x86)\Embarcadero\Studio\37.0\bin\rsvars.bat"
cd /d "%~dp0"

set SUITES=ParserSmoke ResilienceSmoke StagedParseSmoke DProjSmoke SemaSmoke SemaTypeSmoke SemaXTypeSmoke SemaOverloadSmoke ConvSmoke SemaProjectSmoke SemaNavSmoke DfmSmoke SemaCompleteSmoke AsyncSmoke UnitListSmoke NavHistorySmoke DemoSettingsSmoke DcuSmoke FormatSmoke UsesEditSmoke SymbolEditSmoke UnusedScenarioSmoke WarningsSmoke HintDirectiveSmoke DeclWarnSmoke StrConvSmoke IntWarnSmoke UnusedHintSmoke FlowWarnSmoke StmtWarnSmoke TailWarnSmoke WarnThreadsSmoke WarnLightSmoke WarnSettingsSmoke WarnBreadthSmoke
rem The spec coverage suites (2026-12): one group of spec chapters each - g1
rem 01 and B, g2 02-04, g3 05-06, g4 07-10, g5 11-14, g6 15-17, g7 18-20 and C.
rem Expected rows are dcc 37.0's; the PasTree defects they found are left out.
rem The quick ones run always (about 30 s together). The slow ones - the big
rem dcc probe sets, the fuzzers that go through the semantic pass, the huge
rem inputs - take about 9 minutes and run only with `build.bat full` (also
rem -full, /full, -testfull): run them before a release and after a change
rem to the parser or the resolver. They are compiled always.
set SUITES=%SUITES% SpecCov_g1_Cond SpecCov_g1_Lex SpecCov_g2_Parser SpecCov_g2_Fuzz SpecCov_g3_Sema SpecCov_g3_Parse SpecCov_g4_Parser SpecCov_g5_Mutants SpecCov_g6_Fuzz SpecCov_g7_Parser
set SLOW=SpecCov_g1_Fuzz SpecCov_g2_Sema SpecCov_g2_SemaFuzz SpecCov_g2_Depth SpecCov_g4_Sema SpecCov_g5_Probes SpecCov_g6_Sema SpecCov_g7_Diag
set FULL=
for %%A in (%*) do (
  set ARGOK=
  if /i "%%~A"=="full" set ARGOK=1
  if /i "%%~A"=="-full" set ARGOK=1
  if /i "%%~A"=="/full" set ARGOK=1
  if /i "%%~A"=="-testfull" set ARGOK=1
  if not defined ARGOK (
    set BADARG=%%~A
    goto :badarg
  )
  set FULL=1
)
set RUN=%SUITES%
if defined FULL (
  set RUN=!SUITES! !SLOW!
  echo === full mode: the slow spec coverage suites run too ===
)
set DCU32=%~dp0..\out\dcu\win32
if not exist out mkdir out
if not exist "%DCU32%" mkdir "%DCU32%"

echo === building ===
for %%T in (%SUITES% %SLOW%) do (
  dcc32 -B -Q -$Q+ -$R+ -U"%BDS%\lib\win32\release;..\source;..\demo;." -Eout -N0"%DCU32%" "%%T.dpr"
  if errorlevel 1 goto :fail
)

echo === running ===
set FAILED=
for %%T in (!RUN!) do (
  echo --- %%T
  "out\%%T.exe"
  rem Not `if errorlevel 1`: a crash exits NEGATIVE (an access violation is
  rem -1073741819), which that test passes as success.
  if !errorlevel! neq 0 set FAILED=!FAILED! %%T
)

echo.
if not "!FAILED!"=="" (
  echo SUITES FAILED:!FAILED!
  exit /b 1
)
echo all suites passed
exit /b 0

:badarg
echo unknown argument: !BADARG! - the only one is full
exit /b 2

:fail
echo.
echo BUILD FAILED
exit /b 1
