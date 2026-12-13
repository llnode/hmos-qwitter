/**
 * Pure state classifier for X web login pages (supports both 2026 `/i/jf/onboarding/web?mode=login`
 * JetFuel Onboarding UI and legacy `/i/flow/login` OCF flow, including full 2FA / TOTP / SMS /
 * Email / Backup Code / Passkey fallback).
 */
export function classifyCloudLoginDom(dom = {}, ctx = {}) {
  const hasAuth = Boolean(ctx.hasAuth);
  const hasCt0 = Boolean(ctx.hasCt0);
  const curUrl = String(ctx.curUrl || '');
  const identifierSubmitted = Boolean(ctx.identifierSubmitted);
  const passwordSubmitted = Boolean(ctx.passwordSubmitted);
  const hasPendingPassword = Boolean(ctx.hasPendingPassword);

  const onLoginFlowUrl = /\/(i\/flow\/login|i\/jf\/onboarding|login|account\/login_challenge|account\/login_verification)/i.test(curUrl);
  const heading = String(dom.heading || '').trim();
  const alertText = String(dom.alertText || '').trim();
  const inputSig = String(dom.inputSig || '');
  const switchMethodLabel = String(dom.switchMethodLabel || '').trim();
  const methodChoices = Array.isArray(dom.methodChoices) ? dom.methodChoices.filter(Boolean) : [];
  const headingAsksChoice = /(请从下方选择|从下方选择|选择一项|選擇一項|选择验证|選擇驗證|选择登录|選擇登入|选择电邮|選擇電郵|电邮或手机|電郵或手機|邮箱或手机|郵箱或手機|发送验证码到|發送驗證碼到|将验证码发送到|將驗證碼發送到|choose an option|select an option|choose a verification|select a method|choose one|pick one|how would you like to|choose email|choose phone|where should we send|verify your identity)/i.test(heading);

  if (hasAuth && hasCt0 && !onLoginFlowUrl && !dom.hasPassword && !dom.hasCodeInput && !dom.hasCaptcha) {
    return { state: 'signed_in', inputSig, prompt: heading };
  }

  // Strictly stop if X presents a CAPTCHA / Arkose human verification challenge (never attempt to bypass)
  if (dom.hasCaptcha || /arkose|funcaptcha|authenticate your account|prove you.?re human|验证你是真人|人机验证/i.test(heading)) {
    return {
      state: 'captcha_required',
      inputSig,
      prompt: heading || 'X 要求完成人机验证（CAPTCHA）',
      message: 'X 触发了人机验证（CAPTCHA），服务端无法自动完成；请改用本机登录后同步 Cookie，或稍后再试。',
    };
  }

  // Single-screen form with both truly visible username and password fields
  if (dom.hasUsername && dom.hasPassword && !identifierSubmitted && !passwordSubmitted) {
    return { state: 'username_and_password', inputSig, prompt: heading, alertText };
  }

  // Password step (only truly visible, non-inert password input)
  if (dom.hasPassword) {
    return { state: 'password', inputSig, prompt: heading, alertText };
  }

  // Multi-method / option picker (takes priority when choices exist and no password/code input is active, OR when >=2 choices exist)
  const hasChoiceOptions =
    methodChoices.length >= 2 ||
    (methodChoices.length >= 1 && (headingAsksChoice || (!dom.hasCodeInput && !dom.hasUsername && !dom.hasGenericTextInput)));
  if (hasChoiceOptions && (identifierSubmitted || passwordSubmitted)) {
    // If user already supplied password and X asks "Choose password vs email code" before password step, auto-pick Password!
    if (!passwordSubmitted && hasPendingPassword) {
      const pwdChoice = methodChoices.find((c) =>
        /(use\s+password|enter\s+password|sign in with password|log in with password|^password$|使用密码|使用密碼|输入密码|輸入密碼|密码登录|密碼登入|^密码$|^密碼$)/i.test(c) &&
        !/(forgot|reset|忘记|忘記|重置)/i.test(c)
      );
      if (pwdChoice) {
        return {
          state: 'auto_choose_method',
          choiceLabel: pwdChoice,
          inputSig,
          prompt: heading,
        };
      }
    }
    return {
      state: 'challenge',
      challengeType: 'choose_method',
      inputSig,
      prompt: heading || '请从下方选择一项',
      alertText,
      choices: methodChoices,
      canSwitchMethod: Boolean(switchMethodLabel),
      switchMethodLabel,
    };
  }

  // Explicit 2FA / OTP / OCF code input, OR any text input shown after password submission
  if (dom.hasCodeInput || (passwordSubmitted && dom.hasGenericTextInput)) {
    const lower = heading.toLowerCase();
    const is2fa =
      passwordSubmitted ||
      dom.codeInputKind === 'otp' ||
      /code|验证码|驗證碼|two-factor|2fa|authenticator|身份验证|验证器|驗證器|backup|备用码|備用碼|email|邮箱|郵箱|sms|短信|簡訊|确认码|確認碼|one-time|confirmation/.test(lower);
    return {
      state: 'challenge',
      challengeType: is2fa ? '2fa' : 'verify_identifier',
      inputSig,
      prompt: heading || (is2fa ? '请输入 X 二步验证码（验证器 App / 邮箱 / 短信 / 备用码）' : '请输入你的 X 用户名、邮箱或手机号完成确认'),
      alertText,
      canSwitchMethod: Boolean(switchMethodLabel),
      switchMethodLabel,
    };
  }

  if (headingAsksChoice && (identifierSubmitted || passwordSubmitted)) {
    return {
      state: 'challenge',
      challengeType: 'choose_method',
      inputSig,
      prompt: heading,
      alertText,
      choices: methodChoices,
      canSwitchMethod: Boolean(switchMethodLabel),
      switchMethodLabel,
    };
  }

  // Security Key / Passkey screen with no text/code input visible
  if ((dom.hasPasskeyPrompt || /passkey|security key|webauthn|安全密钥|通行密钥|物理密钥/i.test(heading)) && (identifierSubmitted || passwordSubmitted)) {
    if (switchMethodLabel) {
      return {
        state: 'switch_method_auto',
        inputSig,
        prompt: heading,
        switchMethodLabel,
      };
    }
    return {
      state: 'error',
      inputSig,
      message: '该账号当前要求使用硬件安全密钥 / Passkey 验证，VPS 无头浏览器无法直接触碰实体密钥；请改用「本机登录后同步 Cookie」，或在 X 安全设置中添加验证器 App / 备用码后重试。',
    };
  }

  // Username / email / phone step (or post-identifier unusual-activity confirmation challenge)
  if (dom.hasUsername || dom.hasGenericTextInput) {
    if (identifierSubmitted && !passwordSubmitted && !alertText) {
      const lower = heading.toLowerCase();
      const is2fa = /code|验证码|驗證碼|two-factor|2fa|authenticator|确认码|確認碼/.test(lower);
      return {
        state: 'challenge',
        challengeType: is2fa ? '2fa' : 'verify_identifier',
        inputSig,
        prompt: heading || (is2fa ? '请输入 X 发送的验证码' : 'X 要求二次确认：请输入你的用户名、邮箱或手机号'),
        alertText,
        canSwitchMethod: Boolean(switchMethodLabel),
        switchMethodLabel,
      };
    }
    return { state: 'username', inputSig, prompt: heading, alertText };
  }

  if (hasAuth && hasCt0 && !onLoginFlowUrl) {
    return { state: 'signed_in', inputSig, prompt: heading };
  }

  if (alertText) {
    return { state: 'error', inputSig, message: alertText };
  }

  return { state: 'loading', inputSig, prompt: heading };
}
