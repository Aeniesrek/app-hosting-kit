# モックプロバイダー（mock_provider）で account 層を検証する。実際の AWS には接続しない。
mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }
}

variables {
  budget_email = "test@example.com"
}

run "creates_one_oidc_provider_and_budget" {
  command = plan
  assert {
    condition     = aws_iam_openid_connect_provider.github.url == "https://token.actions.githubusercontent.com"
    error_message = "OIDC プロバイダーの URL が正しくない"
  }
  assert {
    condition     = length(aws_budgets_budget.monthly) == 1
    error_message = "予算アラートが作られない"
  }
}

run "budget_can_be_disabled" {
  command = plan
  variables {
    budget_enabled = false
  }
  assert {
    condition     = length(aws_budgets_budget.monthly) == 0
    error_message = "budget_enabled = false なのに予算アラートが作られる"
  }
}
