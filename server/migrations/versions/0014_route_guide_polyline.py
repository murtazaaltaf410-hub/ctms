"""Route guide polyline for admin route search (supabase/migrations/0014_route_guide_polyline.sql).

Revision ID: 0014
Revises: 0013
"""

from migrations.sqlfile import run_sql_file

revision = "0014"
down_revision = "0013"
branch_labels = None
depends_on = None


def upgrade() -> None:
    run_sql_file("0014_route_guide_polyline.sql")


def downgrade() -> None:
    raise NotImplementedError("Forward-only migrations; restore from backup instead.")
