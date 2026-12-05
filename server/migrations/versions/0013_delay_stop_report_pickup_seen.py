"""Delay since, stop report location, pickup seen (supabase/migrations/0013_delay_stop_report_pickup_seen.sql).

Revision ID: 0013
Revises: 0012
"""

from migrations.sqlfile import run_sql_file

revision = "0013"
down_revision = "0012"
branch_labels = None
depends_on = None


def upgrade() -> None:
    run_sql_file("0013_delay_stop_report_pickup_seen.sql")


def downgrade() -> None:
    raise NotImplementedError("Forward-only migrations; restore from backup instead.")
