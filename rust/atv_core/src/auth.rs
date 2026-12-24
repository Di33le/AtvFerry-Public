use plume_core::auth::{Account, TwoFactorAction, TwoFactorMethod, TwoFactorRequest};
use plume_store::{account_from_session, AccountStore};
use serde::Serialize;

use crate::callbacks::{CallbackCtx, TrustedPhoneJson, TwoFactorActionJson, TwoFactorRequestJson};
use crate::error::{CoreError, Result};
use crate::state::{accounts_path, anisette_config, data_dir, DEFAULT_ANISETTE_URL, FALLBACK_ANISETTE_URL};

#[derive(Debug, Serialize)]
pub struct SessionStatus {
    pub signed_in: bool,
    pub email: Option<String>,
    pub first_name: Option<String>,
    pub team_id: Option<String>,
}

pub async fn login(
    email: &str,
    password: &str,
    anisette_url: &str,
    callbacks: CallbackCtx,
) -> Result<SessionStatus> {
    let email = email.trim().to_string();
    if email.is_empty() || password.is_empty() {
        return Err(CoreError::InvalidArg("email and password are required".into()));
    }

    let preferred = if anisette_url.trim().is_empty() {
        DEFAULT_ANISETTE_URL.to_string()
    } else {
        anisette_url.trim().to_string()
    };

    callbacks.log("login", 5, &format!("Signing in with Anisette server {preferred}"));

    match login_with_server(&email, password, &preferred, callbacks).await {
        Ok(status) => Ok(status),
        Err(first) if preferred != FALLBACK_ANISETTE_URL => {
            callbacks.log(
                "login",
                8,
                &format!("Primary Anisette server failed ({first}); trying {FALLBACK_ANISETTE_URL}"),
            );
            login_with_server(&email, password, FALLBACK_ANISETTE_URL, callbacks).await
        }
        Err(first) => Err(first),
    }
}

async fn login_with_server(
    email: &str,
    password: &str,
    anisette_url: &str,
    callbacks: CallbackCtx,
) -> Result<SessionStatus> {
    let config = anisette_config(email, anisette_url, true)?;
    let email_owned = email.to_string();
    let password_owned = password.to_string();

    let account = Account::login(
        {
            let email_owned = email_owned.clone();
            let password_owned = password_owned.clone();
            move || Ok((email_owned.clone(), password_owned.clone()))
        },
        {
            move |request: TwoFactorRequest| prompt_two_factor(callbacks, request)
        },
        config,
    )
    .await?;

    callbacks.log("login", 70, "Apple ID accepted; creating developer session");
    let gsa = account_from_session(email_owned.clone(), account).await?;
    let mut store = AccountStore::load(&Some(accounts_path()?)).await?;
    store.accounts_add(gsa.clone()).await?;

    callbacks.log("login", 100, "Signed in");
    Ok(SessionStatus {
        signed_in: true,
        email: Some(gsa.email().clone()),
        first_name: Some(gsa.first_name().clone()),
        team_id: Some(gsa.team_id().clone()),
    })
}

fn prompt_two_factor(callbacks: CallbackCtx, request: TwoFactorRequest) -> std::result::Result<TwoFactorAction, String> {
    let method = match request.method {
        TwoFactorMethod::Device => "device",
        TwoFactorMethod::Sms => "sms",
    };
    callbacks.log(
        "2fa",
        -1,
        match request.method {
            TwoFactorMethod::Device => "Enter the 6-digit code sent to your trusted Apple device",
            TwoFactorMethod::Sms => "Enter the 6-digit SMS verification code",
        },
    );
    let payload = TwoFactorRequestJson {
        method: method.to_string(),
        trusted_phone_numbers: request
            .trusted_phone_numbers
            .iter()
            .map(|phone| TrustedPhoneJson {
                id: phone.id,
                last_two_digits: phone.last_two_digits.clone(),
                number_with_dial_code: phone.number_with_dial_code.clone(),
            })
            .collect(),
    };
    let json = serde_json::to_string(&payload).map_err(|e| e.to_string())?;
    match callbacks.prompt_tfa(&json).map_err(|e| e.to_string())? {
        TwoFactorActionJson::Code { code } => {
            let digits: String = code.chars().filter(|c| c.is_ascii_digit()).collect();
            if digits.len() != 6 {
                return Err("verification code must be 6 digits".into());
            }
            Ok(TwoFactorAction::SubmitCode(digits))
        }
        TwoFactorActionJson::Sms { phone_id } => Ok(TwoFactorAction::SendSms(phone_id)),
    }
}

pub async fn session_status() -> Result<SessionStatus> {
    let store = AccountStore::load(&Some(accounts_path()?)).await?;
    Ok(match store.selected_account() {
        Some(account) => SessionStatus {
            signed_in: true,
            email: Some(account.email().clone()),
            first_name: Some(account.first_name().clone()),
            team_id: Some(account.team_id().clone()),
        },
        None => SessionStatus {
            signed_in: false,
            email: None,
            first_name: None,
            team_id: None,
        },
    })
}

pub async fn logout() -> Result<()> {
    let path = accounts_path()?;
    let mut store = AccountStore::load(&Some(path)).await?;
    if let Some(account) = store.selected_account().cloned() {
        let email = account.email().clone();
        store.accounts_remove(&email).await?;
        let _ = plume_core::reset_state_file_for_account(&data_dir()?, &email);
    }
    Ok(())
}

pub async fn developer_session() -> Result<(plume_core::developer::DeveloperSession, String, String)> {
    let store = AccountStore::load(&Some(accounts_path()?)).await?;
    let account = store
        .selected_account()
        .ok_or_else(|| CoreError::msg("Sign in with an Apple ID first"))?
        .clone();
    let email = account.email().clone();
    let team_id = if account.team_id().is_empty() {
        String::new()
    } else {
        account.team_id().clone()
    };
    let config = anisette_config(&email, DEFAULT_ANISETTE_URL, false)?;
    let session = plume_core::developer::DeveloperSession::new(
        email.clone(),
        account.adsid().clone(),
        account.xcode_gs_token().clone(),
        config,
    )
    .await?;
    let team_id = if team_id.is_empty() {
        session
            .qh_list_teams()
            .await?
            .teams
            .first()
            .map(|team| team.team_id.clone())
            .ok_or_else(|| CoreError::msg("No developer team found for this Apple ID"))?
    } else {
        team_id
    };
    Ok((session, team_id, email))
}
