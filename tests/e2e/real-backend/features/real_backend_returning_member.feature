Feature: Signing up and returning to a club
  Scenario: A new account reaches organization setup
    When a new administrator signs up with a valid password
    Then the new administrator can name their organization

  Scenario: An existing administrator signs back in from the dashboard
    Given I am signed in as the seeded administrator
    When I sign out and sign back in without reloading
    Then I am back on my club dashboard
