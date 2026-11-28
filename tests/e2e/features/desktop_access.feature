Feature: Desktop build identity and shareable invitations

  Scenario: An administrator checks the build at sign-in and shares an invite from Account Settings
    Given I am signed out on the sign-in page
    Then the sign-in page offers the browser access appropriate to this build
    Given I am logged into SquadLogic
    When I open Account Settings and create an invite with the keyboard
    Then Account Settings shares the complete invite code at the reachable web origin
    And the dashboard identifies the installed build when present
