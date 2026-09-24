@echo off
setlocal
set "ROOT=%~dp0"
set "PYTHON=%LOCALAPPDATA%\Programs\Python\Python311\python.exe"

if not exist "%PYTHON%" (
  echo Python 3.11 was not found at:
  echo   %PYTHON%
  echo Install Python 3.11 and run this file again.
  pause
  exit /b 1
)

if not exist "%ROOT%.venv\Scripts\python.exe" (
  echo Creating Python 3.11 environment...
  "%PYTHON%" -m venv "%ROOT%.venv" || exit /b 1
)

"%ROOT%.venv\Scripts\python.exe" -c "import fastapi, uvicorn, fitz, faster_whisper, rapidocr, onnxruntime" >nul 2>&1
if errorlevel 1 (
  echo Installing application packages. This can take several minutes...
  "%ROOT%.venv\Scripts\python.exe" -m pip install --upgrade pip || exit /b 1
  "%ROOT%.venv\Scripts\python.exe" -m pip install -r "%ROOT%requirements.txt" || exit /b 1
)

cd /d "%ROOT%"
"%ROOT%.venv\Scripts\python.exe" run.py
