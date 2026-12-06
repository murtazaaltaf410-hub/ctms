"""Student fees, payment orders and card scans (supabase/migrations/0015_student_fees.sql, ADR-12).

Revision ID: 0015
Revises: 0014
"""

from migrations.sqlfile import run_sql_file

revision = "0015"
down_revision = "0014"
branch_labels = None
depends_on = None


def upgrade() -> None:
    run_sql_file("0015_student_fees.sql")


def downgrade() -> None:
    raise NotImplementedError("Forward-only migrations; restore from backup instead.")
