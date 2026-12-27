import 'package:pica_comic/network/cloudflare.dart';
import 'package:pica_comic/network/res.dart';
import 'models.dart';

typedef HanimeFavoriteRequest = Future<Res<bool>> Function();
typedef HanimeChallengeVerifier = Future<bool> Function(
    CloudflareException challenge);

Future<Res<bool>> runHanimeFavoriteAction(
  HanimeFavoriteRequest request, {
  HanimeChallengeVerifier? verifyChallenge,
}) async {
  final result = await request();
  if (!result.error) return result;
  final challenge = CloudflareException.fromString(result.errorMessage ?? '');
  if (challenge == null) return result;

  // /save and /subscribe only accept POST; verify on the site root instead.
  final uri = Uri.tryParse(challenge.url);
  final verification = uri?.origin == hanimeBaseUrl &&
          (uri?.path == '/save' || uri?.path == '/subscribe')
      ? const CloudflareException('$hanimeBaseUrl/')
      : challenge;

  final verified = verifyChallenge == null
      ? await _verifyChallenge(verification)
      : await verifyChallenge(verification);
  if (!verified) return result;
  return await request();
}

Future<bool> _verifyChallenge(CloudflareException challenge) async {
  var verified = false;
  await passCloudflare(challenge, () => verified = true);
  return verified;
}
