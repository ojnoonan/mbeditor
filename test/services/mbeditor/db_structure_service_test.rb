# frozen_string_literal: true

require "test_helper"

module Mbeditor
  class DbStructureServiceTest < ActiveSupport::TestCase
    test "a non-PostgreSQL database returns ok:false instead of raising" do
      result = DbStructureService.call
      assert_equal false, result[:ok]
      assert_match(/PostgreSQL|ActiveRecord/, result[:error])
    end

    test "available? is false for a non-PostgreSQL adapter" do
      refute DbStructureService.available?
    end

    test "available? is false when ActiveRecord cannot answer" do
      refute DbStructureService.available?(Object.new)
    end

    test "an unreachable database returns ok:false" do
      pool = Object.new
      def pool.with_connection = raise(IOError, "down")
      base = Struct.new(:connection_pool).new(pool)
      result = DbStructureService.call(base)
      assert_equal({ ok: false, error: "Database structure unavailable (IOError)" }, result)
    end

    # Real Postgres only: MBEDITOR_PG_URL=postgres:///scratch plus the pg gem.
    class PostgresTest < Minitest::Test
      SCHEMA = "mbe_dbs_test"

      # Some CI legs boot the dummy without ActiveRecord at all.
      if defined?(ActiveRecord::Base)
        class PgBase < ActiveRecord::Base
          self.abstract_class = true
        end
      end

      def setup
        skip "set MBEDITOR_PG_URL to run" unless ENV["MBEDITOR_PG_URL"] && defined?(PgBase)
        begin
          require "pg"
        rescue LoadError
          skip "pg gem not installed"
        end
        @base = PgBase
        @base.establish_connection(ENV["MBEDITOR_PG_URL"])
        @conn = @base.connection
        @conn.execute("DROP SCHEMA IF EXISTS #{SCHEMA} CASCADE")
        @conn.execute(fixture_sql)
        @ext = adopt_into_extension
      end

      def teardown
        return unless @conn

        @conn.execute("DROP EXTENSION IF EXISTS citext CASCADE")
        @conn.execute("DROP SCHEMA IF EXISTS #{SCHEMA} CASCADE")
        @base.remove_connection
      end

      # Make an enum and a table extension-owned (deptype 'e') the way a real
      # extension's members are. Needs superuser and citext; otherwise skipped.
      def adopt_into_extension
        @conn.execute(<<~SQL)
          CREATE EXTENSION IF NOT EXISTS citext SCHEMA #{SCHEMA};
          CREATE TYPE #{SCHEMA}.ext_enum AS ENUM ('x');
          CREATE TABLE #{SCHEMA}.ext_table (id int);
          ALTER EXTENSION citext ADD TYPE #{SCHEMA}.ext_enum;
          ALTER EXTENSION citext ADD TABLE #{SCHEMA}.ext_table;
        SQL
        true
      rescue ActiveRecord::StatementInvalid
        false
      end

      def fixture_sql
        <<~SQL
          CREATE SCHEMA #{SCHEMA};
          CREATE TYPE #{SCHEMA}.mood AS ENUM ('sad', 'ok', 'happy');
          CREATE TYPE #{SCHEMA}.pair AS (a integer, b text);
          CREATE DOMAIN #{SCHEMA}.posint AS integer NOT NULL DEFAULT 1 CHECK (VALUE > 0);
          CREATE TABLE #{SCHEMA}.owners (id bigserial PRIMARY KEY, email text NOT NULL UNIQUE);
          CREATE TABLE #{SCHEMA}.pets (
            id bigserial PRIMARY KEY,
            owner_id bigint NOT NULL REFERENCES #{SCHEMA}.owners (id),
            name text NOT NULL DEFAULT 'rex',
            age #{SCHEMA}.posint,
            mood #{SCHEMA}.mood,
            CONSTRAINT age_sane CHECK (age < 100),
            CONSTRAINT one_name EXCLUDE USING btree (name WITH =)
          );
          CREATE INDEX pets_owner_idx ON #{SCHEMA}.pets (owner_id);
          COMMENT ON TABLE #{SCHEMA}.pets IS 'it''s a pet';
          COMMENT ON COLUMN #{SCHEMA}.pets.name IS 'the name';
          CREATE VIEW #{SCHEMA}.pet_names AS SELECT name FROM #{SCHEMA}.pets;
          CREATE MATERIALIZED VIEW #{SCHEMA}.pet_counts AS SELECT owner_id, count(*) AS n FROM #{SCHEMA}.pets GROUP BY owner_id;
          CREATE INDEX pet_counts_idx ON #{SCHEMA}.pet_counts (owner_id);
        SQL
      end

      def objects
        result = DbStructureService.call(@base)
        assert result[:ok], result[:error].inspect
        result[:objects].select { |o| o[:schema] == SCHEMA }.to_h { |o| [[o[:kind], o[:name]], o[:ddl]] }
      end

      def test_kinds_and_ddl
        o = objects
        assert_equal %w[composite domain enum materialized_view table view], o.keys.map(&:first).uniq.sort
        pets = o.fetch(["table", "pets"])
        assert_includes pets, "CREATE TABLE #{SCHEMA}.pets ("
        assert_includes pets, "name text DEFAULT 'rex'::text NOT NULL"
        assert_includes pets, "PRIMARY KEY (id)"
        assert_includes pets, "FOREIGN KEY (owner_id) REFERENCES #{SCHEMA}.owners(id)"
        assert_includes pets, "CONSTRAINT age_sane CHECK"
        assert_includes pets, "EXCLUDE USING btree (name WITH =)"
        assert_includes pets, "CREATE INDEX pets_owner_idx ON #{SCHEMA}.pets"
        refute_includes pets, "INDEX pets_pkey"
        assert_includes pets, "COMMENT ON TABLE #{SCHEMA}.pets IS 'it''s a pet';"
        assert_includes pets, "COMMENT ON COLUMN #{SCHEMA}.pets.name IS 'the name';"
        assert_includes o.fetch(["table", "owners"]), "UNIQUE (email)"
        assert_includes o.fetch(["view", "pet_names"]), "CREATE VIEW #{SCHEMA}.pet_names AS"
        assert_match(/CREATE MATERIALIZED VIEW .*pet_counts AS.*CREATE INDEX pet_counts_idx/m, o.fetch(["materialized_view", "pet_counts"]))
        assert_includes o.fetch(["enum", "mood"]), "'sad',\n  'ok',\n  'happy'"
        assert_includes o.fetch(["composite", "pair"]), "a integer,\n  b text"
        assert_includes o.fetch(["domain", "posint"]), "AS integer NOT NULL DEFAULT 1 CONSTRAINT posint_check CHECK"
      end

      def test_available_for_postgres
        assert DbStructureService.available?(@base)
      end

      def test_extension_objects_are_excluded
        skip "citext extension unavailable" unless @ext
        names = objects.keys.map(&:last)
        refute_includes names, "ext_enum"
        refute_includes names, "ext_table"
      end

      def test_transaction_is_read_only_and_rolled_back
        # a write inside the service's transaction would raise; here we prove the
        # statements it issues leave the session writable and the DB unchanged.
        before = @conn.select_value("SELECT count(*) FROM pg_class")
        objects
        assert_equal before, @conn.select_value("SELECT count(*) FROM pg_class")
        assert_equal "off", @conn.select_value("SHOW transaction_read_only")
        assert_equal "0", @conn.select_value("SELECT count(*) FROM #{SCHEMA}.pets").to_s
        err = assert_raises(ActiveRecord::StatementInvalid) do
          @conn.transaction do
            @conn.execute("SET TRANSACTION READ ONLY")
            @conn.execute("CREATE TABLE #{SCHEMA}.nope (id int)")
          end
        end
        assert_match(/read-only/i, err.message)
      end
    end
  end
end
