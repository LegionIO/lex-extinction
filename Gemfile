# frozen_string_literal: true

source 'https://rubygems.org'

gemspec

# Compile against the preview ABI instead of loading the precompiled SQLite extension.
gem 'sqlite3', force_ruby_platform: RUBY_VERSION.start_with?('4.1.') && RUBY_PATCHLEVEL.negative?

# CI stages unpublished companions. Local bundles can use sibling checkouts.
companions = File.expand_path('.ci-dependencies', __dir__)
{
  'legion-data'         => '../../legion-data',
  'lex-agentic-defense' => '../lex-agentic-defense',
  'lex-privatecore'     => '../../extensions/lex-privatecore'
}.each do |name, relative|
  path = File.directory?(companions) ? File.join(companions, name) : File.expand_path(relative, __dir__)
  gem name, path: path if File.directory?(path)
end

gem 'rspec', '~> 3.13'
gem 'rubocop', '~> 1.75', require: false
gem 'rubocop-legion', '~> 0.1', require: false
gem 'rubocop-rspec', '~> 3.9', require: false
