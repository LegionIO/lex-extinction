# frozen_string_literal: true

source 'https://rubygems.org'

gemspec

# Exercise the Defense-owned model and the same Data Local API in CI and sibling checkouts.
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
