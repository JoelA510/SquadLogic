Feature: Desktop access on the signed-in website
  Scenario: A browser signed in to a different account cannot change the desktop account's grant
    Given I am signed in as the seeded administrator
    When I open desktop access for another account
    Then the website asks for the matching desktop account without offering revocation
