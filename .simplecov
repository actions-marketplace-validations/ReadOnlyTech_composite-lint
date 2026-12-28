# bashcov's report (CI's Bash test coverage) covers what the tests run, not the tests themselves
SimpleCov.skip "/tests/"

# HTML (with its coverage.json, which tests/all.sh reads the total from) and Cobertura XML
# (coverage/coverage.xml), for GitHub's code coverage
require "simplecov-cobertura"
SimpleCov.formatters = [SimpleCov::Formatter::HTMLFormatter, SimpleCov::Formatter::CoberturaFormatter]
