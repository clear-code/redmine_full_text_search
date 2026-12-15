require File.expand_path('../test_helper', __FILE__)
require File.expand_path('../../../../test/application_system_test_case', __FILE__)

# Don't output the startup messages of Puma.
Capybara.server = :puma, { Silent: true }
