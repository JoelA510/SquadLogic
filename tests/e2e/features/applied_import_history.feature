Feature: Recover an applied import after reopening Data Import
  Scenario: The uploader reviews, cancels, and then rolls back the exact saved field import
    Given I am logged into SquadLogic as an "admin"
    And I have navigated to the Data Import page
    And I upload a valid field slot CSV file
    When I validate the field slot CSV import for later review
    And I apply the reviewed field slot CSV import
    Then the import result heading has keyboard focus
    And the field slot CSV import should update the facilities database
    Given I have navigated to the Data Import page
    Then the restored completed import shows full progress
    When I review the saved field file
    Then axe finds no serious or critical violations on "applied import review" in the "light" theme
    When I switch to the dark theme behind the open dialog
    Then axe finds no serious or critical violations on "applied import review" in the "dark" theme
    When I cancel the historical rollback
    Then the reviewed field file still shows Applied
    When I confirm rollback of that saved field file
    Then the imported field slot should be removed from the facilities database
    And a new Data Import visit shows that exact field file was rolled back
