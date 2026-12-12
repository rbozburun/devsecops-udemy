#!/bin/bash
set -euo pipefail # Strict Mode, fails imimediately if any command fails. Don't execute next commands.

echo "=== STEP 1: Install dependencies ==="
sudo apt-get update
sudo apt-get install -y dos2unix openjdk-21-jdk-headless curl ca-certificates jq
sudo install -m 0755 -d /etc/apt/keyrings 


echo "=== STEP 2: Create Jenkins user ==="
if ! id -u jenkins &>/dev/null; then
    sudo useradd -m -d /home/jenkins -s /bin/bash jenkins
    echo "Jenkins user created"
else
    echo "Jenkins user already exists"
fi

sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc
echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu \
  $(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}") stable" | \
  sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
sudo apt-get update

# Install docker packages
sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo docker run hello-world

sudo usermod -aG docker "$USER"
sudo usermod -aG docker jenkins

echo "=== STEP 3: Prepare Jenkins service directory ==="
sudo mkdir -p /usr/local/jenkins-service
sudo chown -R jenkins:jenkins /usr/local/jenkins-service


echo "=== STEP 4: Download Jenkins agent jar ==="
if [ ! -f /usr/local/jenkins-service/agent.jar ]; then
    sudo curl -sSL http://<IP>:8080/jnlpJars/agent.jar -o /usr/local/jenkins-service/agent.jar
    sudo chown jenkins:jenkins /usr/local/jenkins-service/agent.jar
    sudo chmod 640 /usr/local/jenkins-service/agent.jar
    echo "agent.jar downloaded"
else
    echo "agent.jar already exists"
fi

echo "=== STEP 5: Create start-agent.sh inside service dir ==="
cat <<'EOF' | sudo tee /usr/local/jenkins-service/start-agent.sh >/dev/null
#!/bin/bash
set -e

exec java -jar /usr/local/jenkins-service/agent.jar \
  -url http://<IP>:8080/ \
  -secret @/usr/local/jenkins-service/.env  \
  -name "TR-Slave1" \
  -webSocket \
  -workDir "/home/jenkins"
EOF

sudo chmod 750 /usr/local/jenkins-service/start-agent.sh
sudo chown jenkins:jenkins /usr/local/jenkins-service/start-agent.sh

echo "=== STEP 6: Create systemd service ==="
cat <<EOF | sudo tee /etc/systemd/system/jenkins-agent.service >/dev/null
[Unit]
Description=Jenkins Agent
After=network.target

[Service]
User=jenkins
WorkingDirectory=/home/jenkins
EnvironmentFile=/usr/local/jenkins-service/.env
ExecStart=/bin/bash /usr/local/jenkins-service/start-agent.sh
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

sudo chmod 644 /etc/systemd/system/jenkins-agent.service

echo "=== STEP 7: Enable and start Jenkins agent service ==="
sudo systemctl daemon-reload
sudo systemctl enable --now jenkins-agent
sudo systemctl status jenkins-agent --no-pager


echo "=== STEP 8: Add swap size for jenkins slave, needed for long running tasks ==="
sudo fallocate -l 2G /swapfile
sudo chmod 600 /swapfile
sudo mkswap /swapfile
sudo swapon /swapfile 
sudo -u jenkins free -h 
sudo systemctl restart jenkins-agent

echo "STEP 9: === Install Security Tools ==="

# Pull Terrascan Docker image
sudo docker pull tenable/terrascan #We use sudo because we don't have docker permissions yet, need to login

# Verify installation
echo "Verifying Terrascan installation..."
if sudo docker run --rm tenable/terrascan version; then
    echo "Terrascan successfully installed and verified!"
else
    echo "Terrascan installation failed!"
    exit 1
fi

# Pull TruffleHog Docker image
sudo docker pull trufflesecurity/trufflehog #We use sudo because we don't have docker permissions yet, need to login

# Verify installation
echo "Verifying TruffleHog installation..."
if sudo docker run --rm trufflesecurity/trufflehog --version; then
    echo "TruffleHog successfully installed and verified!"
else
    echo "TruffleHog installation failed!"
    exit 1
fi


# Pull Trivy Docker image
sudo docker pull aquasec/trivy

# Verify installation
echo "Verifying Trivy installation..."
if sudo docker run --rm aquasec/trivy --version; then
    echo "Trivy successfully installed and verified!"
else
    echo "Trivy installation failed!"
    exit 1
fi


# Install kubectl
KUBECTL_VERSION=v1.37.1
curl -fsSLo /tmp/kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl"
sudo install -o root -g root -m 0755 /tmp/kubectl /usr/local/bin/kubectl
rm /tmp/kubectl

# Verify installation
echo "Verifying kubectl installation..."
if kubectl version --client; then
    echo "kubectl successfully installed and verified!"
else
    echo "kubectl installation failed!"
    exit 1
fi

# Pull ZAP Docker image
sudo docker pull zaproxy/zap-stable

# Verify installation
echo "Verifying ZAP installation..."
if sudo docker run --rm zaproxy/zap-stable zap.sh -version; then
    echo "ZAP successfully installed and verified!"
else
    echo "ZAP installation failed!"
    exit 1
fi





