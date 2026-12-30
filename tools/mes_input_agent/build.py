# -*- coding: utf-8 -*-
# 한 파일로 묶기 :  python3 build.py  →  tools/MES자동투입.bat  (더블클릭용. 파이썬 부분은 그대로 이 폴더의 파일들이다)
#   python3 build.py --check  : 묶인 파일이 지금 소스와 같은지만 본다 (다르면 1)
import ast, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(os.path.dirname(HERE), 'MES자동투입.bat')
MODS = ('core', 'login', 'pimmes', 'main')


def boot():
    t = ast.parse(open(os.path.join(HERE, 'main.py'), encoding='utf-8').read())
    ns = {}
    exec(compile(ast.Module([n for n in t.body if isinstance(n, ast.Assign) and getattr(n.targets[0], 'id', '') == 'BOOT'], []), 'boot', 'exec'), ns)
    b = ns['BOOT']
    assert '"' not in b and '%' not in b and '\n' not in b and b.isascii() and len(b) < 2000, '배치 머리에 넣을 수 없는 글자'
    return b


HEAD = r'''@echo off
rem MES auto input (QR coil -> PIMMES). Keep this part ASCII. The Python part starts at the first MOD marker line.
setlocal
title MES auto input
set "MIA_SELF=%~f0"
set "PY="
for %%C in ("%~dp0venv\Scripts\python.exe" "%~dp0.venv\Scripts\python.exe") do if not defined PY if exist "%%~C" set "PY=%%~C"
if not defined PY for /f "delims=" %%P in ('py -3 -c "import sys;print(sys.executable)" 2^>nul') do if exist "%%P" set "PY=%%P"
if not defined PY for /f "delims=" %%P in ('python -c "import sys;print(sys.executable)" 2^>nul') do if exist "%%P" set "PY=%%P"
for %%V in (314 313 312 311 310 39 38) do for %%R in ("%LOCALAPPDATA%\Programs\Python" "%ProgramFiles%" "%SystemDrive%") do if not defined PY if exist "%%~R\Python%%V\python.exe" set "PY=%%~R\Python%%V\python.exe"
for %%C in ("%USERPROFILE%\anaconda3\python.exe" "%USERPROFILE%\miniconda3\python.exe" "%ProgramData%\anaconda3\python.exe") do if not defined PY if exist "%%~C" set "PY=%%~C"
if not defined PY for /f "delims=" %%Q in ('powershell -NoProfile -Command "(Get-Process python,pythonw -ErrorAction SilentlyContinue).Path" 2^>nul') do if not defined PY if exist "%%~dpQpython.exe" set "PY=%%~dpQpython.exe"
if not defined PY goto nopy
"%PY%" -X utf8 -c "@BOOT@"
if "%ERRORLEVEL%"=="3" exit /b 0
goto fin
:nopy
echo.
echo   Python was not found on this PC.
echo   Run this file on the PC that has the MES sync program (mes_monitor).
:fin
echo.
if not defined MIA_QUIET pause
exit /b
'''


def build():
    parts = [HEAD.replace('@BOOT@', boot())]
    assert all(ord(c) < 128 for c in parts[0]), '배치 머리는 ASCII 만'
    for m in MODS:
        src = open(os.path.join(HERE, m + '.py'), encoding='utf-8').read().replace('\r\n', '\n')
        assert not any(l.startswith('#==MOD ') for l in src.split('\n')), m
        compile(src, m + '.py', 'exec')
        parts.append('#==MOD %s==#\n%s' % (m, src if src.endswith('\n') else src + '\n'))
    return ''.join(parts).replace('\n', '\r\n').encode('utf-8')


if __name__ == '__main__':
    b = build()
    if '--check' in sys.argv:
        same = os.path.isfile(OUT) and open(OUT, 'rb').read() == b
        print('같음' if same else '다름: python3 build.py 를 다시 돌리세요')
        sys.exit(0 if same else 1)
    with open(OUT, 'wb') as f:
        f.write(b)
    print('%s · %d바이트 · %d줄' % (os.path.basename(OUT), len(b), b.count(b'\n')))
