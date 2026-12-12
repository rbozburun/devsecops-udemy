# Configure AWS provider
provider "aws" {
  region  = "eu-north-1"                  # AWS region where resources will be created
  profile = "<PROFILE>"      # AWS CLI profile defined in ~/.aws/config
}

variable "jenkins_secret" {
  type        = string
  description = "Secret for Jenkins agent" # add secret while apply -var jenkins_secret=SECRET
}

# Security Group - defines inbound/outbound traffic rules for the EC2 instance
resource "aws_security_group" "main" {
  name        = "ec2_slave_sg_tr"         # Security group name
  description = "Allow SSH inbound traffic"

  # Inbound rule: allow SSH access
  ingress = [
    {
      description      = "SSH"            # Rule description
      from_port        = 22               # Start of port range (22 = SSH)
      to_port          = 22               # End of port range
      protocol         = "tcp"            # Protocol type
      cidr_blocks      = ["0.0.0.0/0"]    # Allow from all IPv4 addresses (⚠ can be restricted for security)
      ipv6_cidr_blocks = []               # No IPv6 access
      prefix_list_ids  = []               # Not using AWS prefix lists
      security_groups  = []               # Not referencing other SGs
      self             = false            # Do not allow traffic from same SG
    }
  ]

  # Outbound rule: allow all traffic from instance to internet
  egress = [
    {
      description      = "Allow all outbound traffic" # Rule description
      from_port        = 0                            # All ports
      to_port          = 0                            # All ports
      protocol         = "-1"                         # -1 = all protocols
      cidr_blocks      = ["0.0.0.0/0"]                # Allow to all IPv4 addresses
      ipv6_cidr_blocks = []                           # No IPv6 access
      prefix_list_ids  = []                           # Not using AWS prefix lists
      security_groups  = []                           # Not referencing other SGs
      self             = false                        # No Security Group self-reference (if it's true, allows traffic for other vms located in same SG)
    }
  ]
}

# EC2 Instance - creates a virtual machine in AWS
resource "aws_instance" "temp_ec2" {
  ami                    = "ami-0fd9576cca965bd19"                   # Example: Ubuntu AMI ID
  instance_type          = "t3.large"            # Example: t2.micro
  key_name               = "aws-key"            # AWS key pair name for SSH access
  vpc_security_group_ids = [aws_security_group.main.id] # Attach security group defined above

  root_block_device {
    volume_size = 50        # Disk size in GB
    volume_type = "gp3"     
    delete_on_termination = true
  }
  
  # File provisioner - copy startup.sh from local machine to EC2 instance
  provisioner "file" {
    source      = "C:/Users/Administrator/Desktop/iac/startup.sh"      # Local path to script
    destination = "/home/ubuntu/startup.sh"    # Destination path on EC2
  }

  # SSH connection details (used by provisioners)
  connection {
    type        = "ssh"                        # Protocol used
    host        = self.public_ip               # Connect to instance public IP
    user        = "ubuntu"                     # Default Ubuntu AMI user
    private_key = file("C:/Users/Administrator/Desktop/aws-key.pem")    # Path to private key file
    timeout     = "5m"                         # Max wait time for connection
  }

  # Remote-exec provisioner - run commands inside EC2 after creation
  provisioner "remote-exec" {
    inline = [
      "sudo apt update",
      "sudo apt install dos2unix -y", # Ensure dos2unix is installed before use
      "sudo dos2unix /home/ubuntu/startup.sh", # Convert line endings to handle Windows/Linux differences
      "sudo mkdir -p /usr/local/jenkins-service",

      // The user 'jenkins' doesn't exist yet, so we use 'tee' with 'sudo' which makes the file root-owned. 
      // We'll handle owenership later in the script.
      "echo '${var.jenkins_secret}' | sudo tee /usr/local/jenkins-service/.env > /dev/null",

      "chmod +x /home/ubuntu/startup.sh",// Make script executable
      // Add a short delay to mitigate timing issues before execution

      "sleep 10",
      "/home/ubuntu/startup.sh"    // Execute script
    ]
  }

  # Add Name tag (shows up in AWS console under 'Name')
  tags = {
    Name = "<NAME>"                   # Instance name tag
  }
}
