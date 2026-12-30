# 시험 공통 : 시험용 PostgreSQL 에 psql 로 붙는다.  MIA_PSQL 로 접속 명령을 바꿀 수 있다 (예: "psql -h /tmp/pg -p 5499 -U postgres")
import os, subprocess
HERE = os.path.dirname(os.path.abspath(__file__)); REPO = os.path.abspath(os.path.join(HERE, '..', '..', '..'))
PSQL = os.environ.get('MIA_PSQL', 'psql -U postgres').split()
SQL = os.environ.get('MIA_SQL', os.path.join(REPO, 'sql', 'kiosk_input.sql'))
def psql(db, sql):
    return subprocess.run(PSQL + ['-d', db, '-AtXq', '-v', 'ON_ERROR_STOP=1'], input=sql, capture_output=True, text=True)
