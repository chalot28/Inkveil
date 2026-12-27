import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:local_auth/local_auth.dart';
import 'package:flutter/services.dart';

/// Result of biometric authentication attempt
enum AuthResult {
  success,      // User authenticated successfully
  failed,       // User cancelled or failed authentication
  noCredentials // Device has no lock screen / security credentials
}

/// Service for biometric authentication
class BiometricService {
  final LocalAuthentication _auth = LocalAuthentication();

  /// Check if biometric authentication is available on this device
  Future<bool> canAuthenticate() async {
    if (!kIsWeb && Platform.isLinux) {
      return false;
    }
    try {
      final canCheck = await _auth.canCheckBiometrics;
      final isSupported = await _auth.isDeviceSupported();
      
      print('canCheckBiometrics: $canCheck, isDeviceSupported: $isSupported');
      
      if (!canCheck && !isSupported) {
        print('No biometric or device security available');
        return false;
      }
      
      // Get available biometrics to check if any are enrolled
      final biometrics = await _auth.getAvailableBiometrics();
      print('Available biometrics: $biometrics');
      
      // If no biometrics enrolled AND device doesn't support device credentials
      // This means the user has no lock screen set up
      if (biometrics.isEmpty && !isSupported) {
        print('No biometrics enrolled and no device credentials');
        return false;
      }
      
      return true;
    } on PlatformException catch (e) {
      // Handle specific error codes
      if (e.code == 'no_fragment_activity') {
        print('Biometric not available: Activity is not a FragmentActivity');
        return false;
      }
      if (e.code == 'NotAvailable') {
        print('Biometric not available: Security credentials not available');
        return false;
      }
      print('Error checking biometric availability: $e');
      return false;
    } catch (e) {
      print('Error checking biometric availability: $e');
      return false;
    }
  }

  /// Get list of available biometric types
  Future<List<BiometricType>> getAvailableBiometrics() async {
    if (!kIsWeb && Platform.isLinux) {
      return [];
    }
    try {
      return await _auth.getAvailableBiometrics();
    } catch (e) {
      print('Error getting available biometrics: $e');
      return [];
    }
  }

  /// Authenticate user with biometrics
  /// Returns AuthResult indicating success, failure, or no credentials
  Future<AuthResult> authenticate({
    String reason = 'Xác thực để mở khóa Vault',
  }) async {
    try {
      final bool canAuth = await canAuthenticate();
      if (!canAuth) {
        print('Cannot authenticate - returning noCredentials');
        return AuthResult.noCredentials;
      }

      final result = await _auth.authenticate(
        localizedReason: reason,
        options: AuthenticationOptions(
          stickyAuth: true,
          biometricOnly: false, // Allow PIN/Pattern as fallback
        ),
      );
      
      return result ? AuthResult.success : AuthResult.failed;
    } on PlatformException catch (e) {
      print('Biometric authentication error: $e');
      // If security credentials not available, allow access
      if (e.code == 'NotAvailable' || 
          e.code == 'NotEnrolled' ||
          e.code == 'PasscodeNotSet') {
        print('No security credentials set - returning noCredentials');
        return AuthResult.noCredentials;
      }
      return AuthResult.failed;
    }
  }

  /// Stop authentication (cancel)
  Future<void> stopAuthentication() async {
    try {
      await _auth.stopAuthentication();
    } catch (e) {
      print('Error stopping authentication: $e');
    }
  }
}
