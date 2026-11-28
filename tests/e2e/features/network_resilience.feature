Feature: Network Resilience and Offline Recovery
  As a coach or admin in the field
  I want the application to handle network drops gracefully
  So that I do not lose my roster or schedule edits when my connection drops

  Scenario: Graceful failure when persistence edge function times out
    Given the season "Fall 2025" is active and schedules are published
    And I am logged into the SquadLogic dashboard as an "Admin"
    Given 24 players are imported into the "U10" program
    And I ask the Teams page for 2 teams of at most 12 players
    And I press "Generate Teams" on the Teams page
    When the application attempts to sync the changes
    And the network connection drops or the API returns a 504 Timeout
    Then the user should see a "Sync Failed - Retrying..." banner
    And the generated rosters should remain in their staged state locally
