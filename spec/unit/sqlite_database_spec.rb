require "active_record"
require "sqlite3"

RSpec.describe JobGuard::Infrastructure::SqliteDatabase do
  before { allow(described_class).to receive(:root).and_return(workspace) }

  def config(database, environment: "test", name: "primary", adapter: "sqlite3")
    ActiveRecord::Base && ActiveRecord::DatabaseConfigurations::HashConfig.new(environment, name, { adapter: adapter, database: database })
  end

  def create(name = "app.sqlite3", *statements)
    path = File.join(workspace, name)
    FileUtils.mkdir_p(File.dirname(path))
    SQLite3::Database.new(path) { |database| (["CREATE TABLE schema_migrations (version TEXT)"] + statements).each { |sql| database.execute(sql) } }
    path
  end

  def known(*configs)
    allow(ActiveRecord::Base).to receive(:configurations).and_return(ActiveRecord::DatabaseConfigurations.new(configs))
  end

  def ownership
    JobGuard::Infrastructure::Ownership
  end

  it "claims an empty file and recognises its owner" do
    create("app.sqlite3", "INSERT INTO schema_migrations VALUES ('1')", "CREATE TABLE orders (id INTEGER)")
    database = described_class.new(config("app.sqlite3"))

    expect { ownership.verify!(database, "shop") }.to raise_error(JobGuard::OwnershipError, /no JobGuard ownership marker/)
    expect(ownership.claim!(database, "shop's")).to eq(:claimed)
    expect(ownership.claim!(database, "shop's")).to eq(:already_claimed)
    expect { ownership.verify!(database, "shop's") }.not_to raise_error
    expect { ownership.verify!(database, "other") }.to raise_error(JobGuard::OwnershipError, /another owner/)
  end

  it "refuses a file with rows, whatever its tables are called" do
    create("app.sqlite3", 'CREATE TABLE "odd ""name" (id INTEGER)', 'INSERT INTO "odd ""name" VALUES (1)')
    expect { ownership.claim!(described_class.new(config("app.sqlite3")), "shop") }.to raise_error(JobGuard::OwnershipError, /already contains data/)
  end

  it "keeps the marker when every table is emptied and loses it with the file" do
    path = create("app.sqlite3", "CREATE TABLE orders (id INTEGER)")
    database = described_class.new(config(path))
    ownership.claim!(database, "shop")
    SQLite3::Database.new(path) { |raw| raw.execute("DELETE FROM orders") }
    expect { ownership.verify!(database, "shop") }.not_to raise_error
    File.delete(path)
    expect { database.read_marker }.to raise_error(JobGuard::PreflightError, /does not exist/)
    create
    expect(database.read_marker).to be_nil
  end

  it "stays inside the application and away from other environments" do
    create("storage/production.sqlite3")
    outside = Dir.mktmpdir
    File.write(File.join(outside, "x.sqlite3"), "")
    File.symlink(File.join(outside, "x.sqlite3"), File.join(workspace, "link.sqlite3"))
    File.symlink("storage/production.sqlite3", File.join(workspace, "test.sqlite3"))
    known(config("storage/production.sqlite3", environment: "production"), config(":memory:", environment: "development"))

    [File.join(outside, "x.sqlite3"), "link.sqlite3", "../up.sqlite3"].each do |path|
      expect { described_class.new(config(path)).verify_host!([]) }.to raise_error(JobGuard::UnsafeEndpointError, /outside/)
    end
    expect { described_class.new(config("test.sqlite3")).verify_host!([]) }.to raise_error(JobGuard::UnsafeEndpointError, /production environment/)
    create("fine.sqlite3")
    expect { described_class.new(config("fine.sqlite3")).verify_host!([]) }.not_to raise_error
  ensure
    FileUtils.remove_entry(outside)
  end

  it "refuses databases that a worker cannot share and files that are not SQLite" do
    [":memory:", "file:app.sqlite3?mode=memory", ""].each do |name|
      expect { described_class.new(config(name)) }.to raise_error(JobGuard::PreflightError, /plain SQLite file/)
    end
    File.write(File.join(workspace, "text.sqlite3"), "not a database at all, just some text" * 50)
    expect { described_class.new(config("text.sqlite3")).read_marker }.to raise_error(JobGuard::PreflightError, /cannot be read/)
  end

  it "is chosen by adapter, and other databases are refused" do
    known(config("a.sqlite3"), config("b", name: "queue", adapter: "postgresql"))
    expect(JobGuard::Infrastructure::Databases.configured("test").map(&:class)).to eq([described_class, JobGuard::Infrastructure::PostgresDatabase])
    known(config("shop", adapter: "mysql2"))
    expect { JobGuard::Infrastructure::Databases.configured("test") }.to raise_error(JobGuard::PreflightError, /mysql2.*PostgreSQL and SQLite/)
  end
end
