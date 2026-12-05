import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';
import 'package:openim_common/openim_common.dart';

import '../../theme/app_tokens.dart';
import '../../utils/auth/services/oauth_service_factory.dart';
import '../../utils/auth/third_party_login_widget.dart';
import '../../widgets/app_backdrop.dart';
import '../../widgets/app_buttons.dart';
import 'login_logic.dart';

class LoginPage extends StatelessWidget {
  final logic = Get.find<LoginLogic>();

  LoginPage({super.key});

  @override
  Widget build(BuildContext context) {
    return AppBrandBackdrop(
      child: Material(
        color: Colors.transparent,
        child: TouchCloseSoftKeyboard(
          child: _buildLayout(context),
        ),
      ),
    );
  }

  /// Build page layout
  Widget _buildLayout(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          padding: EdgeInsets.only(bottom: 24.h),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: constraints.maxHeight,
            ),
            child: IntrinsicHeight(
              child: Column(
                children: [
                  _buildHeader(context),
                  _buildLoginCard(context),
                  _buildRegisterLink(),
                  _buildThirdPartyLogin(),
                  const Spacer(),
                  _buildVersionInfo(context),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Brand mark + welcome copy with a gentle entrance.
  Widget _buildHeader(BuildContext context) {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final scheme = Theme.of(context).colorScheme;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration:
          reduceMotion ? Duration.zero : const Duration(milliseconds: 520),
      curve: AppCurves.emphasized,
      builder: (context, value, child) => Opacity(
        opacity: value,
        child: Transform.translate(
          offset: Offset(0, 14 * (1 - value)),
          child: child,
        ),
      ),
      child: Padding(
        padding: EdgeInsets.only(top: 78.h),
        child: Column(
          children: [
            GestureDetector(
              onDoubleTap: logic.configService,
              child: Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadii.xl + 5),
                  color: scheme.surface.withValues(alpha: 0.62),
                  border: Border.all(
                    color: scheme.surface.withValues(alpha: 0.85),
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.brand.withValues(alpha: 0.22),
                      blurRadius: 30,
                      offset: const Offset(0, 12),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadii.xl),
                  child: Image.asset(
                    ImageRes.loginLogo,
                    package: 'openim_common',
                    width: 76.w,
                    height: 76.w,
                    fit: BoxFit.cover,
                  ),
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              StrRes.welcome,
              style: AppTypography.headline.copyWith(
                color: scheme.onSurface,
                fontSize: 22,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Form surface card: tabs + credentials + primary CTA.
  Widget _buildLoginCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: EdgeInsets.fromLTRB(24.w, 28.h, 24.w, 0),
      padding: EdgeInsets.fromLTRB(20.w, 18.h, 20.w, 20.h),
      decoration: BoxDecoration(
        color: scheme.surface.withValues(alpha: 0.86),
        borderRadius: BorderRadius.circular(AppRadii.xl),
        border: Border.all(color: scheme.outline.withValues(alpha: 0.7)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        children: [
          _buildTabView(context),
          const SizedBox(height: AppSpacing.md),
          Obx(
            () => AppPrimaryButton(
              label: StrRes.login,
              onPressed: logic.enabled.value ? logic.login : null,
              enabled: logic.enabled.value,
            ),
          ),
        ],
      ),
    );
  }

  /// Tab view with phone / email / account credentials.
  Widget _buildTabView(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.5);
    return SizedBox(
      height: 214.h * scale,
      width: double.infinity,
      child: Column(
        children: [
          _buildTabBar(context),
          Flexible(child: _buildTabBarView()),
        ],
      ),
    );
  }

  /// Build tab bar
  Widget _buildTabBar(BuildContext context) {
    return Obx(() => TabBar(
          tabs: LoginType.values.map((e) => Tab(text: e.name)).toList(),
          controller: logic.tabController,
          isScrollable: true,
          indicatorColor: Styles.c_0089FF,
          labelColor: Styles.c_0089FF,
          unselectedLabelColor: Theme.of(context).colorScheme.onSurfaceVariant,
          tabAlignment: TabAlignment.start,
          labelPadding: const EdgeInsets.only(right: 16),
          overlayColor: WidgetStateProperty.all(Colors.transparent),
          dividerHeight: 0.5,
          onTap: _handleTabTap,
        ));
  }

  /// Handle tab tap
  void _handleTabTap(int index) {
    logic.loginType.value = LoginType.fromRawValue(index);
    logic.operateType = logic.loginType.value;
    FocusScope.of(Get.context!).unfocus();
    logic.phoneCtrl.clear();
    logic.pwdCtrl.clear();
  }

  /// Build tab bar view content
  Widget _buildTabBarView() {
    return TabBarView(
      controller: logic.tabController,
      physics: const NeverScrollableScrollPhysics(),
      children: [
        _buildPhoneEmailInput(LoginType.phone),
        _buildPhoneEmailInput(LoginType.email),
        _buildAccountInput(),
      ],
    );
  }

  /// Build phone/email input view
  Widget _buildPhoneEmailInput(LoginType type) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildAccountInputField(type),
        const SizedBox(height: AppSpacing.xs),
        _buildPasswordOrVerificationSection(),
        const SizedBox(height: AppSpacing.xxs),
        _buildBottomActionRow(),
      ],
    );
  }

  /// Build account input field
  Widget _buildAccountInputField(LoginType type) {
    return Obx(() => InputBox.account(
          label: '',
          hintText: type.hintText,
          code: logic.areaCode.value,
          onAreaCode:
              type == LoginType.phone ? logic.openCountryCodePicker : null,
          controller: logic.phoneCtrl,
          focusNode: logic.accountFocus,
          keyBoardType: type == LoginType.phone
              ? TextInputType.phone
              : TextInputType.text,
        ));
  }

  /// Build password or verification code section
  Widget _buildPasswordOrVerificationSection() {
    return Column(
      children: [
        Obx(() => Offstage(
              offstage: !logic.isPasswordLogin.value,
              child: _buildPasswordInputField(),
            )),
        Obx(() => Offstage(
              offstage: logic.isPasswordLogin.value,
              child: _buildVerificationCodeInputField(),
            )),
      ],
    );
  }

  /// Build password input field
  Widget _buildPasswordInputField() {
    return InputBox.password(
      label: '',
      hintText: StrRes.plsEnterPassword,
      controller: logic.pwdCtrl,
      focusNode: logic.pwdFocus,
    );
  }

  /// Build verification code input field
  Widget _buildVerificationCodeInputField() {
    return InputBox.verificationCode(
      label: StrRes.verificationCode,
      hintText: StrRes.plsEnterVerificationCode,
      controller: logic.verificationCodeCtrl,
      onSendVerificationCode: logic.getVerificationCode,
    );
  }

  /// Build bottom action row
  Widget _buildBottomActionRow() {
    return Row(
      children: [
        _buildForgetPasswordLink(),
        const Spacer(),
        _buildToggleLoginTypeLink(),
      ],
    );
  }

  /// Build forget password link
  Widget _buildForgetPasswordLink() {
    return StrRes.forgetPassword.toText
      ..style = Styles.ts_8E9AB0_12sp
      ..onTap = logic.forgetPassword;
  }

  /// Build toggle login type link
  Widget _buildToggleLoginTypeLink() {
    return Obx(() => (logic.isPasswordLogin.value
            ? StrRes.verificationCodeLogin
            : StrRes.passwordLogin)
        .toText
      ..style = Styles.ts_0089FF_12sp
      ..onTap = logic.togglePasswordType);
  }

  /// Build account input view
  Widget _buildAccountInput() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildAccountInputField(LoginType.account),
        const SizedBox(height: AppSpacing.xs),
        _buildPasswordInputField(),
      ],
    );
  }

  /// Build register link
  Widget _buildRegisterLink() {
    return Column(
      children: [
        const SizedBox(height: AppSpacing.md),
        Obx(() => Visibility(
              visible: logic.loginType.value != LoginType.account,
              child: _buildRegisterRichText(),
            )),
      ],
    );
  }

  /// Build register rich text
  Widget _buildRegisterRichText() {
    return RichText(
      text: TextSpan(
        text: StrRes.noAccountYet,
        style: Styles.ts_8E9AB0_12sp,
        children: [
          TextSpan(
            text: StrRes.registerNow,
            style: Styles.ts_0089FF_12sp,
            recognizer: TapGestureRecognizer()
              ..onTap = _showRegisterBottomSheet,
          )
        ],
      ),
    );
  }

  /// Show register bottom sheet
  void _showRegisterBottomSheet() {
    showCupertinoModalPopup(
      context: Get.context!,
      builder: (BuildContext context) {
        return CupertinoActionSheet(
          actions: [
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(context);
                logic.operateType = LoginType.email;
                logic.registerNow();
              },
              child: Text('${StrRes.email} ${StrRes.registerNow}'),
            ),
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.pop(context);
                logic.operateType = LoginType.phone;
                logic.registerNow();
              },
              child: Text('${StrRes.phoneNumber} ${StrRes.registerNow}'),
            ),
          ],
          cancelButton: CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(context),
            child: Text(StrRes.cancel),
          ),
        );
      },
    );
  }

  /// Build third party login section.
  ///
  /// Client IDs are injected with `--dart-define` (see [Config]). When none
  /// are configured the whole section is hidden instead of rendering buttons
  /// that cannot complete a login.
  Widget _buildThirdPartyLogin() {
    final config = ThirdPartyLoginConfig.conditional(
      googleClientId: Config.googleCurrentClientId,
      googleRedirectUri: Config.googleCurrentRedirectUri,
      githubClientId: Config.githubClientId,
      githubRedirectUri: Config.githubRedirectUri,
      githubCustomScheme: Config.githubCustomScheme,
      githubServerTokenEndpoint: Config.githubServerTokenEndpoint,
    );
    if (!config.hasProviders) return const SizedBox.shrink();

    return Padding(
      padding: EdgeInsets.only(top: AppSpacing.lg),
      child: ThirdPartyLoginWidget(
        config: config,
        enabledProviders: [
          if (config.googleConfig != null) OAuthProvider.google,
          if (config.githubSecureConfig != null) OAuthProvider.githubSecure,
        ],
        onLoginSuccess: logic.handleThirdPartyLogin,
        onLoginFailure: logic.handleThirdPartyLoginError,
      ),
    );
  }

  /// Build version info
  Widget _buildVersionInfo(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      children: [
        24.verticalSpace,
        Obx(() => logic.versionInfo.value.toText
          ..style = AppTypography.caption.copyWith(
            color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
          )),
        28.verticalSpace,
      ],
    );
  }
}
