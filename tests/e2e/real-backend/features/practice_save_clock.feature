Feature: Practice run completion on the local backend

  Scenario: An authenticated save supplies the completion but omits the start
    Then the practice persistence endpoint stores the supplied completion as both run timestamps
