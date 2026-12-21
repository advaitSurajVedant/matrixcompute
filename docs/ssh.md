# SSH setup in PowerShell

Git, local simulation and synthesis work without SSH. GitHub and EC2 each
have their own list of trusted public keys. Configure each service separately.

## Find an existing key

```powershell
Get-ChildItem "$HOME\.ssh\*.pub"
ssh-keygen -lf "$HOME\.ssh\id_ed25519.pub"
Get-Content "$HOME\.ssh\id_ed25519.pub" -Raw | Set-Clipboard
```

The final command copies the public line, starting with `ssh-ed25519`.
Only share the `.pub` file. Keep the private file, passphrase, AWS access
credentials and tokens off the repository and out of chat.

If there is no existing pair, create one with a passphrase. Run this only
when you need a new pair. Choose a new filename if asked to overwrite a key.

```powershell
ssh-keygen -t ed25519 -C "logmatrix-dev"
```

## Push to a new private GitHub repository

1. In [GitHub SSH keys](https://github.com/settings/keys) choose **New SSH key**,
   set the type to **Authentication Key** and paste the public line.
2. Test with `ssh -T git@github.com`. On first connection, compare the host
   key with [GitHub's published fingerprints](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints).
   Successful authentication prints your username and can exit with status 1
   because GitHub does not provide an interactive shell.
3. At [New repository](https://github.com/new), create an empty private repo.
   Leave README, license and .gitignore unchecked. From the local repository
   root substitute the owner and repo you actually created in the commands.

```powershell
git remote -v
git remote add origin git@github.com:OWNER/logmatrix.git
git push -u origin main
```

If a remote is already listed, verify its destination before pushing. The
workflow in `.github/workflows/rtl.yml` will run on a push to main if
Actions is enabled. Review your account's Actions usage settings first.

## SSH into an AWS Linux FPGA development machine

For a **new** instance, import the public key in the same AWS Region using
**EC2 > Key Pairs > Import key pair**, then choose that key pair at launch.
If a team manages the machine, give its administrator the public line.
Importing a key pair does not change login keys on an existing instance.

Use the username and DNS name from the instance's **Connect** page.
The `-i` option must point to the matching private key on your computer.

```powershell
ssh -i "$HOME\.ssh\id_ed25519" USER@EC2_DNS
```

Verify the server fingerprint with the instance owner before accepting
a new host key. Keep the private key on the client machine. An alternative
to cloning from GitHub on the remote machine is to transfer a Git bundle.

```powershell
git bundle create ..\logmatrix.bundle main
scp -i "$HOME\.ssh\id_ed25519" ..\logmatrix.bundle USER@EC2_DNS:~/
```

On the Linux machine run the following in a directory without an existing
`logmatrix` checkout.

```bash
git clone -b main ~/logmatrix.bundle logmatrix
cd logmatrix
python3 run.py model
python3 run.py test
```

The last command requires Icarus Verilog and VVP. A bundle is a snapshot.
To synchronize future commits, configure the proper Git remote separately.

References include [GitHub SSH setup](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/adding-a-new-ssh-key-to-your-github-account),
[GitHub connection test](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/testing-your-ssh-connection)
and [AWS key pair import](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/create-key-pairs.html).
