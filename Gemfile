source 'https://rubygems.org'

gemspec

gem 'brakeman',           require: false
gem 'bundler-audit',      require: false
gem 'json',               '< 3',        require: false  # json 3 removed JSON.parse's options arg and generate's quirks_mode; ActiveSupport's JSON adapter still passes both
gem 'loofah',             '>= 2.25.1',  require: false  # CVE: GHSA-46fp-8f5p-pf2m
gem 'capybara',           require: false
gem 'cuprite',            require: false
gem 'haml_lint',          require: false
gem 'minitest-reporters', require: false
gem 'puma'
# Pinned to a minor: .rubocop.yml enables new Lint cops, so an unpinned upgrade
# could fail CI with no code change. Bump deliberately.
gem 'rubocop', '~> 1.86.0', require: false
gem 'rubocop-rails',      require: false
# The dummy app is a Sprockets host. mbeditor serves its own assets and needs
# no pipeline; this proves it coexists with one.
gem 'sprockets-rails'
gem 'webmock',            require: false

# Host-provided in production; here only to exercise the optional integrations
# locally. Gated on Ruby >= 3.2 because mini_racer's native extension fails to
# build on the 3.0/3.1 CI legs — and neither gem is needed for the suite
# (JsSyntaxCheckService tests skip without MiniRacer, and the ruby-lsp client
# tests run against a fake stdio server).
if RUBY_VERSION >= '3.2'
  gem 'mini_racer',       require: false
  gem 'ruby-lsp',         require: false
  # Same reason: sqlite3 2.x's native extension fails to build on the 3.0/3.1
  # legs. The dummy app uses it for a real schema behind the model graph, and
  # boots without ActiveRecord entirely when it is absent — which is also a
  # case worth exercising, since plenty of host apps have no ActiveRecord.
  gem 'sqlite3',          '>= 2.0'
end
