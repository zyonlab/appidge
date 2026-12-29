# Check where your download came from

[中文](#中文)

GitHub builds the Appidge installer from the public code and signs a record of which commit it used. You can check that record yourself. This works for build 113 and later; older installers have no record.

1. Install the [GitHub CLI](https://cli.github.com) and sign in with `gh auth login`.
2. Run this on the installer you downloaded:

   ```sh
   gh attestation verify ~/Downloads/appidge-latest.dmg \
     --repo zyonlab/appidge \
     --signer-workflow zyonlab/appidge/.github/workflows/package-signed.yml
   ```

3. If it passes, the file is byte for byte the one GitHub built. To see the commit, add:

   ```sh
   --format json --jq '.[0].verificationResult.signature.certificate.sourceRepositoryDigest'
   ```

If the file was changed in any way, the check fails. Don't install it, and [let us know](../SECURITY.md).

**What this doesn't prove.** It ties the installer to a commit. It doesn't tell you the code in that commit is safe; for that, read the code. You are also trusting GitHub's build machines.

To check Apple's signature as well:

```sh
spctl --assess --verbose --type open --context context:primary-signature ~/Downloads/appidge-latest.dmg
```

## 中文

Appidge 的安装包由 GitHub 用公开代码打包，并签名记录用的是哪次提交。这份记录你可以自己核对。113 及以后的版本才有，更早的安装包没有。

1. 安装 [GitHub CLI](https://cli.github.com)，用 `gh auth login` 登录。
2. 对下载的安装包运行：

   ```sh
   gh attestation verify ~/Downloads/appidge-latest.dmg \
     --repo zyonlab/appidge \
     --signer-workflow zyonlab/appidge/.github/workflows/package-signed.yml
   ```

3. 通过就说明这个文件和 GitHub 打出来的一模一样。想看是哪次提交，在后面加上：

   ```sh
   --format json --jq '.[0].verificationResult.signature.certificate.sourceRepositoryDigest'
   ```

文件只要被改过，核对就会失败。这时不要安装，并[告诉我们](../SECURITY.md)。

**它不能证明什么**：它只说明安装包来自哪次提交，不说明那份代码是安全的，这一点要看代码。另外，你也需要信任 GitHub 的打包机器。
